using System.Text.Json;
using Headroom.Core;
using Xunit;

namespace Headroom.Core.Tests;

sealed class FakeBin : IRecycleBin
{
    public List<string> Sent { get; } = new();
    public bool Emptied { get; private set; }
    public (long Bytes, long Count) Query() => (Emptied ? 0 : 5_000, Emptied ? 0 : 2);
    public void Empty() => Emptied = true;
    public void Send(string path)
    {
        Sent.Add(path);
        if (File.Exists(path)) File.Delete(path); else Directory.Delete(path, true);
    }
}

public sealed class CoreTests : IDisposable
{
    readonly string _sandbox = Path.Combine(Path.GetTempPath(), "headroom-tests-" + Guid.NewGuid().ToString("N"));

    public CoreTests() => Directory.CreateDirectory(_sandbox);
    public void Dispose() { try { Directory.Delete(_sandbox, true); } catch { } }

    string MakeDir(string relative, int bytes = 0, TimeSpan? age = null)
    {
        var path = Path.Combine(_sandbox, relative.Replace('/', Path.DirectorySeparatorChar));
        Directory.CreateDirectory(path);
        var blob = Path.Combine(path, "blob.bin");
        if (bytes > 0) File.WriteAllBytes(blob, new byte[bytes]);
        if (age is { } a)
        {
            if (bytes > 0) File.SetLastWriteTime(blob, DateTime.Now - a);
            Directory.SetLastWriteTime(path, DateTime.Now - a);
        }
        return path;
    }

    string MakeFile(string relative, int bytes)
    {
        var path = Path.Combine(_sandbox, relative.Replace('/', Path.DirectorySeparatorChar));
        Directory.CreateDirectory(Path.GetDirectoryName(path)!);
        File.WriteAllBytes(path, new byte[bytes]);
        return path;
    }

    // Safety guard

    [Fact]
    public void GuardAcceptsMatchingFolderInsideRoot()
    {
        var url = MakeDir("proj/node_modules");
        SafetyGuard.WithRoots(_sandbox).Validate(url, CategoryId.NodeModules);
    }

    [Fact]
    public void GuardRejectsWrongName()
    {
        var url = MakeDir("proj/src");
        var e = Assert.Throws<SafetyException>(() => SafetyGuard.WithRoots(_sandbox).Validate(url, CategoryId.NodeModules));
        Assert.Equal(SafetyProblem.UnexpectedName, e.Problem);
    }

    [Fact]
    public void GuardRejectsOutsideRoot()
    {
        var root = MakeDir("allowed");
        var other = MakeDir("elsewhere/node_modules");
        var e = Assert.Throws<SafetyException>(() => SafetyGuard.WithRoots(root).Validate(other, CategoryId.NodeModules));
        Assert.Equal(SafetyProblem.OutsideAllowedFolders, e.Problem);
    }

    [Fact]
    public void GuardRejectsSiblingRootWithSharedPrefix()
    {
        var root = MakeDir("pro");
        var url = MakeDir("proj/node_modules");
        Assert.Throws<SafetyException>(() => SafetyGuard.WithRoots(root).Validate(url, CategoryId.NodeModules));
    }

    [Fact]
    public void GuardRejectsLinksEvenWithMatchingName()
    {
        var target = MakeDir("real/stuff");
        var link = Path.Combine(_sandbox, "proj", "node_modules");
        Directory.CreateDirectory(Path.GetDirectoryName(link)!);
        Directory.CreateSymbolicLink(link, target);
        var e = Assert.Throws<SafetyException>(() => SafetyGuard.WithRoots(_sandbox).Validate(link, CategoryId.NodeModules));
        Assert.Equal(SafetyProblem.Link, e.Problem);
    }

    [Fact]
    public void DirectChildScopeRejectsDeeperItemsAndTheRoot()
    {
        var cache = MakeDir(".cache");
        var direct = MakeDir(".cache/pre-commit", 1024);
        var deeper = MakeDir(".cache/pre-commit/inner", 1024);
        var guard = new SafetyGuard(new Dictionary<CategoryId, Scope> { [CategoryId.ToolCaches] = new([cache], DirectChildOnly: true) });
        guard.Validate(direct, CategoryId.ToolCaches);
        Assert.Throws<SafetyException>(() => guard.Validate(deeper, CategoryId.ToolCaches));
        Assert.Throws<SafetyException>(() => guard.Validate(cache, CategoryId.ToolCaches));
    }

    [Fact]
    public void CategoryScopesDoNotLeakIntoEachOther()
    {
        var projects = MakeDir("projects");
        var downloads = MakeDir("Downloads");
        var file = MakeFile("Downloads/big.iso", 2048);
        var guard = new SafetyGuard(new Dictionary<CategoryId, Scope>
        {
            [CategoryId.NodeModules] = new([projects]),
            [CategoryId.LargeDownloads] = new([downloads], FilesOnly: true),
        });
        guard.Validate(file, CategoryId.LargeDownloads);
        Assert.Throws<SafetyException>(() => guard.Validate(file, CategoryId.NodeModules));
        var folder = MakeDir("Downloads/some-folder");
        Assert.Equal(SafetyProblem.NotAFile, Assert.Throws<SafetyException>(() => guard.Validate(folder, CategoryId.LargeDownloads)).Problem);
    }

    [Fact]
    public void AppCachesUnderWindowsSystemFoldersAreProtected()
    {
        var local = MakeDir("Local");
        var system = MakeDir("Local/Microsoft/Windows/INetCache/Cache", 1024);
        var chrome = MakeDir("Local/Google/Chrome/User Data/Default/Cache", 1024);
        var guard = new SafetyGuard(new Dictionary<CategoryId, Scope> { [CategoryId.AppCaches] = new([local]) });
        guard.Validate(chrome, CategoryId.AppCaches);
        if (OperatingSystem.IsWindows())
            Assert.Equal(SafetyProblem.ProtectedLocation, Assert.Throws<SafetyException>(() => guard.Validate(system, CategoryId.AppCaches)).Problem);
    }

    [Fact]
    public void SharedSafetyCasesFromSpec()
    {
        using var doc = JsonDocument.Parse(File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "spec", "safety-cases.json")));
        var count = 0;
        foreach (var c in doc.RootElement.GetProperty("cases").EnumerateArray())
        {
            if (!c.GetProperty("platforms").EnumerateArray().Any(p => p.GetString() == "windows")) continue;
            var specId = c.GetProperty("category").GetString()!;
            var category = Categories.FromSpecId(specId);
            Assert.True(category.HasValue, $"Unknown category {specId} in spec");
            var name = c.GetProperty("name").GetString()!;
            Assert.True(SafetyGuard.NameMatches(name, category!.Value) == c.GetProperty("allowed").GetBoolean(), $"{specId} / {name}");
            count++;
        }
        Assert.True(count > 15);
    }

    // Scanners

    [Fact]
    public void GoTempScannerOnlyFindsOldGoFolders()
    {
        MakeDir("go-build111", 4096, TimeSpan.FromDays(3));
        MakeDir("go-link-222", 4096, TimeSpan.FromDays(2));
        MakeDir("go-build333", 4096);
        MakeDir("tmp.unrelated", 4096, TimeSpan.FromDays(9));
        var names = new GoTempScanner(_sandbox).Scan().Items.Select(i => i.Name).OrderBy(n => n);
        Assert.Equal(["go-build111", "go-link-222"], names);
    }

    [Fact]
    public void ProjectScannerFindsTopLevelFoldersAndSkipsRecentNext()
    {
        MakeDir("a/node_modules/dep/node_modules", 1024);
        MakeDir("a/.next", 1024, TimeSpan.FromHours(5));
        MakeDir("b/.next", 1024);
        MakeDir("c/.git/node_modules", 1024);
        var (next, modules, _) = new ProjectScanner([_sandbox]).Scan();
        Assert.Equal(["a"], modules.Items.Select(i => i.Name));
        Assert.Equal(["a"], next.Items.Select(i => i.Name));
    }

    [Fact]
    public void TempFilesScannerSkipsRecentAndGoFolders()
    {
        MakeDir("old-installer", 2_000_000, TimeSpan.FromDays(10));
        MakeDir("fresh", 2_000_000);
        MakeDir("go-build777", 2_000_000, TimeSpan.FromDays(10));
        var scan = new TempFilesScanner(_sandbox).Scan();
        Assert.Equal(["old-installer"], scan.Items.Select(i => i.Name));
    }

    [Fact]
    public void AppCacheScannerFindsCacheFoldersAndSkipsWindowsOwnedOnes()
    {
        MakeDir("Local/Google/Chrome/User Data/Default/Cache", 64 * 1024);
        MakeDir("Local/Microsoft/Windows/INetCache/Cache", 64 * 1024);
        MakeDir("Local/pip/Cache", 64 * 1024);
        var scan = new AppCacheScanner([Path.Combine(_sandbox, "Local")], minimumBytes: 32 * 1024).Scan();
        var item = Assert.Single(scan.Items);
        Assert.Equal("Google Chrome · Cache", item.Name);
    }

    [Fact]
    public void LargeFileScannerFindsBigFilesAndSendsThemToTheBin()
    {
        var downloads = MakeDir("Downloads");
        MakeFile("Downloads/setup.exe", 300 * 1024);
        MakeFile("Downloads/notes.txt", 1024);
        var scan = new LargeFileScanner(downloads, minimumBytes: 200 * 1024).Scan();
        var item = Assert.Single(scan.Items);
        Assert.Equal(ActionKind.MoveToRecycleBin, item.Action);

        var bin = new FakeBin();
        var guard = new SafetyGuard(new Dictionary<CategoryId, Scope> { [CategoryId.LargeDownloads] = new([downloads], FilesOnly: true) });
        var result = new Cleaner(guard, bin).Clean(scan.Items);
        Assert.Equal(1, result.CleanedCount);
        Assert.Equal(0, result.FreedBytes);
        Assert.True(result.TrashedBytes > 0);
        Assert.Single(bin.Sent);
    }

    [Fact]
    public void RecycleBinScannerAndEmpty()
    {
        var bin = new FakeBin();
        var scan = new RecycleBinScanner(bin).Scan();
        var item = Assert.Single(scan.Items);
        var result = new Cleaner(SafetyGuard.WithRoots(_sandbox), bin).Clean([item]);
        Assert.True(bin.Emptied);
        Assert.Equal(5_000, result.FreedBytes);
        Assert.Empty(new RecycleBinScanner(bin).Scan().Items);
    }

    // Cleaner

    [Fact]
    public void CleanerRemovesValidatedFoldersAndReportsSkips()
    {
        var good = MakeDir("go-build999", 4096, TimeSpan.FromDays(3));
        File.SetAttributes(Path.Combine(good, "blob.bin"), FileAttributes.ReadOnly);
        var bad = MakeDir("important", 4096);
        var items = new[]
        {
            new CleanableItem(CategoryId.GoTemp, good, "good", null, 4096, null),
            new CleanableItem(CategoryId.GoTemp, bad, "bad", null, 4096, null),
        };
        var result = new Cleaner(SafetyGuard.WithRoots(_sandbox), new FakeBin()).Clean(items);
        Assert.False(Directory.Exists(good));
        Assert.True(Directory.Exists(bad));
        Assert.Equal(1, result.CleanedCount);
        Assert.Equal(4096, result.FreedBytes);
        Assert.Single(result.Failures);
    }

    [Fact]
    public void EveryCategoryHasAScanGroupAndAllButRecycleBinHaveAScope()
    {
        Assert.Equal(Categories.All.OrderBy(c => c), ScanPlan.Groups.SelectMany(g => g).OrderBy(c => c));
        var guard = SafetyGuard.Standard([_sandbox]);
        Assert.Equal(Categories.All.Where(c => c != CategoryId.RecycleBin).OrderBy(c => c), guard.Scopes.Keys.OrderBy(c => c));
    }

    // Python environments and folders to watch

    /// <summary>A real-looking venv: pyvenv.cfg with a home key, Scripts\python.exe and Lib\site-packages.</summary>
    string MakeVenv(string relative, string cfg = "home = C:\\Python312\ninclude-system-site-packages = false\n",
                    bool python = true, bool sitePackages = true)
    {
        var env = MakeDir(relative);
        File.WriteAllText(Path.Combine(env, "pyvenv.cfg"), cfg);
        if (python) MakeFile(relative + "/Scripts/python.exe", 16);
        if (sitePackages) MakeDir(relative + "/Lib/site-packages");
        return env;
    }

    [Fact]
    public void CategoryTextsAndTiers()
    {
        Assert.Equal(Tier.Review, CategoryId.PythonEnvs.Tier());
        Assert.Equal(Tier.Review, CategoryId.WatchedFolders.Tier());
        Assert.Equal(Tier.OneClick, CategoryId.TempFiles.Tier());
        Assert.Equal("Temp files untouched for a week", CategoryId.TempFiles.Summary());
        Assert.Equal("Create it again and reinstall its packages before working in that project.", CategoryId.PythonEnvs.Consequence());
        Assert.Equal("Removed for good. Only watch folders whose contents can be recreated.", CategoryId.WatchedFolders.Consequence());
        Assert.Equal("pythonEnvs", CategoryId.PythonEnvs.SpecId());
        Assert.Equal(CategoryId.WatchedFolders, Categories.FromSpecId("watchedFolders"));
    }

    [Fact]
    public void ProjectScannerFindsPythonEnvironmentsWhateverTheirName()
    {
        MakeVenv("api/venv");
        MakeDir("api/venv/Lib/site-packages/node_modules", 1024);
        MakeVenv("web/.venv");
        MakeVenv("tool/env-3.11");
        var (_, modules, envs) = new ProjectScanner([_sandbox]).Scan();
        Assert.Equal([".venv in web", "env-3.11 in tool", "venv in api"], envs.Items.Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal));
        var api = envs.Items.Single(i => i.Name == "venv in api");
        Assert.Equal(Path.Combine(_sandbox, "api", "venv"), api.Detail);
        Assert.Equal(CategoryId.PythonEnvs, api.Category);
        Assert.Empty(modules.Items); // the contents of an environment are not searched
    }

    [Fact]
    public void ProjectScannerSkipsVenvWithoutMarkerAndDoesNotDescend()
    {
        MakeDir("old/venv/node_modules", 1024);
        MakeVenv("old/venv/nested");
        MakeDir("other/.venv/inner/node_modules", 1024);
        var (_, modules, envs) = new ProjectScanner([_sandbox]).Scan();
        Assert.Empty(envs.Items);
        Assert.Empty(modules.Items);
    }

    [Fact]
    public void ProjectScannerDoesNotLookInsideOtherSkippedFolders()
    {
        MakeVenv("app/.git/venv");
        MakeVenv("app/target/venv");
        Assert.Empty(new ProjectScanner([_sandbox]).Scan().PythonEnvs.Items);
    }

    [Fact]
    public void ProjectScannerRejectsLookalikes()
    {
        // A repository with a stray pyvenv.cfg and the full layout is a project, not an environment.
        MakeVenv("repo");
        MakeDir("repo/.git");
        MakeVenv("withproject/env");
        MakeFile("withproject/env/pyproject.toml", 16);
        MakeVenv("nohome/venv", cfg: "version = 3.12.1\n");
        MakeVenv("nopython/venv", python: false);
        MakeVenv("nosite/venv", sitePackages: false);
        Assert.Empty(new ProjectScanner([_sandbox]).Scan().PythonEnvs.Items);
    }

    [Fact]
    public void ProjectScannerIgnoresLinkedMarker()
    {
        var env = MakeVenv("proj/venv");
        File.Delete(Path.Combine(env, "pyvenv.cfg"));
        var real = MakeFile("real.cfg", 0);
        File.WriteAllText(real, "home = C:\\Python312\n");
        File.CreateSymbolicLink(Path.Combine(env, "pyvenv.cfg"), real);
        Assert.Empty(new ProjectScanner([_sandbox]).Scan().PythonEnvs.Items);
    }

    [Fact]
    public void PythonEnvironmentLastUsedIncludesProjectFiles()
    {
        var env = MakeVenv("proj/.venv");
        File.SetLastWriteTime(Path.Combine(env, "pyvenv.cfg"), DateTime.Now.AddDays(-30));
        Directory.SetLastWriteTime(env, DateTime.Now.AddDays(-30));
        File.SetLastWriteTime(MakeFile("proj/pyproject.toml", 16), DateTime.Now.AddDays(-20));
        File.SetLastWriteTime(MakeFile("proj/requirements-dev.txt", 16), DateTime.Now.AddDays(-2));
        MakeFile("proj/notes.txt", 16); // not a Python project file
        var item = Assert.Single(new ProjectScanner([_sandbox]).Scan().PythonEnvs.Items);
        Assert.InRange((DateTime.Now - item.LastUsed!.Value).TotalDays, 1.99, 2.01);
    }

    [Fact]
    public void GuardAcceptsOnlyRealPythonEnvironments()
    {
        var guard = SafetyGuard.WithRoots(_sandbox);
        guard.Validate(MakeVenv("good/.venv"), CategoryId.PythonEnvs);

        var bad = new List<string>
        {
            MakeDir("bare/venv", 1024),
            MakeVenv("nohome/venv", cfg: "version = 3.12.1\n"),
            MakeVenv("nopython/venv", python: false),
            MakeVenv("nosite/venv", sitePackages: false),
        };
        var repo = MakeVenv("repo");
        MakeDir("repo/.git");
        bad.Add(repo);
        var project = MakeVenv("proj/env");
        MakeFile("proj/env/setup.py", 16);
        bad.Add(project);
        var folderMarker = MakeVenv("dir/venv");
        File.Delete(Path.Combine(folderMarker, "pyvenv.cfg"));
        MakeDir("dir/venv/pyvenv.cfg");
        bad.Add(folderMarker);
        var linkedMarker = MakeVenv("link/venv");
        File.Delete(Path.Combine(linkedMarker, "pyvenv.cfg"));
        var real = MakeFile("real.cfg", 0);
        File.WriteAllText(real, "home = C:\\Python312\n");
        File.CreateSymbolicLink(Path.Combine(linkedMarker, "pyvenv.cfg"), real);
        bad.Add(linkedMarker);

        foreach (var path in bad)
            Assert.Equal(SafetyProblem.UnexpectedName, Assert.Throws<SafetyException>(() => guard.Validate(path, CategoryId.PythonEnvs)).Problem);
    }

    [Fact]
    public void PyvenvHomeKeyAllowsSpacesAroundEquals()
    {
        Assert.True(SafetyGuard.IsPythonEnvironment(MakeVenv("a/venv", cfg: "home=C:\\Python312\n")));
        Assert.True(SafetyGuard.IsPythonEnvironment(MakeVenv("b/venv", cfg: "version = 3\n  home   =   C:\\Py\n")));
        Assert.False(SafetyGuard.IsPythonEnvironment(MakeVenv("c/venv", cfg: "homepage = x\n# home = y\n")));
    }

    [Fact]
    public void StandardGuardScopesPythonEnvironmentsToProjectFolders()
    {
        var projects = MakeDir("projects");
        var inside = MakeVenv("projects/app/.venv");
        var outside = MakeVenv("elsewhere/.venv");
        var guard = SafetyGuard.Standard([projects], new Locations(home: MakeDir("home")));
        guard.Validate(inside, CategoryId.PythonEnvs);
        Assert.Equal(SafetyProblem.OutsideAllowedFolders, Assert.Throws<SafetyException>(() => guard.Validate(outside, CategoryId.PythonEnvs)).Problem);
    }

    [Fact]
    public void StandardGuardScopesWatchedFoldersToDirectChildren()
    {
        var watched = MakeDir("watched");
        var child = MakeDir("watched/.hidden-cache", 1024);
        var file = MakeFile("watched/3f9a2b", 1024);
        var deeper = MakeDir("watched/.hidden-cache/inner", 1024);
        var link = Path.Combine(watched, "link");
        Directory.CreateSymbolicLink(link, MakeDir("target"));
        var locations = new Locations(home: MakeDir("home"));
        var guard = SafetyGuard.Standard([], locations, [watched]);
        guard.Validate(child, CategoryId.WatchedFolders);
        guard.Validate(file, CategoryId.WatchedFolders);
        Assert.Equal(SafetyProblem.OutsideAllowedFolders, Assert.Throws<SafetyException>(() => guard.Validate(deeper, CategoryId.WatchedFolders)).Problem);
        Assert.Equal(SafetyProblem.IsWatchedFolder, Assert.Throws<SafetyException>(() => guard.Validate(watched, CategoryId.WatchedFolders)).Problem);
        Assert.Equal(SafetyProblem.Link, Assert.Throws<SafetyException>(() => guard.Validate(link, CategoryId.WatchedFolders)).Problem);
        // Without watched folders nothing is in scope.
        Assert.Throws<SafetyException>(() => SafetyGuard.Standard([], locations).Validate(child, CategoryId.WatchedFolders));
    }

    [Fact]
    public void StandardGuardIgnoresRefusedWatchedFolders()
    {
        var home = MakeDir("home");
        var child = MakeDir("home/stuff", 1024);
        var guard = SafetyGuard.Standard([], new Locations(home: home), [home]);
        Assert.Throws<SafetyException>(() => guard.Validate(child, CategoryId.WatchedFolders));
    }

    [Fact]
    public void WatchedFoldersRefuseDangerousFolders()
    {
        var home = MakeDir("home");
        foreach (var name in new[] { "Documents", "Desktop", "Downloads", "AppData" })
            Assert.False(WatchedFolders.IsAllowed(MakeDir("home/" + name), home), name);
        Assert.False(WatchedFolders.IsAllowed(home, home), "the profile folder");
        Assert.False(WatchedFolders.IsAllowed(_sandbox, home), "a folder that contains the profile folder");
        Assert.False(WatchedFolders.IsAllowed(Path.GetPathRoot(_sandbox)!, home), "the drive root");
        Assert.False(WatchedFolders.IsAllowed(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile)), "the real profile folder");
        if (OperatingSystem.IsWindows())
        {
            foreach (var path in new[] { @"C:\", @"C:\Windows", @"C:\Program Files", @"C:\Program Files (x86)", @"C:\Users", @"C:\Windows\" })
                Assert.False(WatchedFolders.IsAllowed(path, home), path);
        }

        var link = Path.Combine(_sandbox, "link");
        Directory.CreateSymbolicLink(link, MakeDir("target"));
        Assert.False(WatchedFolders.IsAllowed(link, home), "a link is never followed");

        Assert.True(WatchedFolders.IsAllowed(MakeDir("home/.surrogent/check-cache"), home));
        Assert.True(WatchedFolders.IsAllowed(MakeDir("build-cache"), home));
        Assert.True(WatchedFolders.IsAllowed(MakeDir("home/Documents/scratch"), home), "inside Documents is fine");
    }

    [Fact]
    public void ChildFolderScannerCanIncludeFiles()
    {
        var parent = MakeDir("watched");
        MakeDir("watched/big-folder", 64 * 1024);
        MakeFile("watched/big.bin", 64 * 1024);
        MakeFile("watched/small.bin", 1024);
        Assert.Equal(["big-folder"], new ChildFolderScanner(CategoryId.WatchedFolders, parent, 32 * 1024).Scan().Items.Select(i => i.Name));
        var all = new ChildFolderScanner(CategoryId.WatchedFolders, parent, 32 * 1024, includeFiles: true).Scan();
        Assert.Equal(["big-folder", "big.bin"], all.Items.Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal));
    }

    [Fact]
    public void ScanPlanScansEveryAllowedWatchedFolder()
    {
        var home = MakeDir("home");
        MakeDir("one/.cache", 6_000_000);
        MakeFile("two/run.tar", 6_000_000);
        MakeDir("two/tiny", 1024);
        MakeDir("home/in-home", 6_000_000); // the profile folder itself is refused, so this is never listed
        var plan = new ScanPlan([], new FakeBin(), new Locations(home: home),
                                [Path.Combine(_sandbox, "one"), Path.Combine(_sandbox, "two"), home]);
        var scan = Assert.Single(plan.Scan(ScanPlan.GroupFor(CategoryId.WatchedFolders)));
        Assert.Equal(CategoryId.WatchedFolders, scan.Id);
        Assert.Equal([".cache", "run.tar"], scan.Items.Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal));
    }

    [Fact]
    public void PythonEnvironmentsShareTheProjectWalk()
    {
        Assert.True(ScanPlan.GroupFor(CategoryId.PythonEnvs).SequenceEqual(new[] { CategoryId.NextBuild, CategoryId.NodeModules, CategoryId.PythonEnvs }));
    }

    // Review fixes: final paths and identities, whole-tree age, environment contents, refusal list, root snapshots

    static void AgeTree(string path, TimeSpan age)
    {
        var when = DateTime.Now - age;
        foreach (var file in Directory.EnumerateFiles(path, "*", SearchOption.AllDirectories)) File.SetLastWriteTime(file, when);
        foreach (var dir in Directory.EnumerateDirectories(path, "*", SearchOption.AllDirectories).Reverse()) Directory.SetLastWriteTime(dir, when);
        Directory.SetLastWriteTime(path, when);
    }

    [Fact]
    public void RealPathHelpers()
    {
        Assert.Equal(@"C:\Users\me", RealPath.StripPrefix(@"\\?\C:\Users\me"));
        Assert.Equal(@"\\server\share\x", RealPath.StripPrefix(@"\\?\UNC\server\share\x"));
        Assert.Equal(@"C:\a", RealPath.StripPrefix(@"C:\a"));
        Assert.Null(RealPath.Of(Path.Combine(_sandbox, "missing")));
        Assert.Null(RealPath.IdentityOf(Path.Combine(_sandbox, "missing")));
        var dir = MakeDir("dir");
        Assert.Equal(RealPath.IdentityOf(dir), RealPath.IdentityOf(Path.Combine(dir, ".")));
        Assert.True(RealPath.IsSameOrInside(Path.Combine(dir, "x"), dir, StringComparison.Ordinal));
        Assert.False(RealPath.IsSameOrInside(dir + "x", dir, StringComparison.Ordinal));
        if (OperatingSystem.IsWindows())
        {
            var link = Path.Combine(_sandbox, "link");
            Directory.CreateSymbolicLink(link, dir);
            MakeDir("dir/x");
            Assert.Equal(RealPath.Of(Path.Combine(dir, "x")), RealPath.Of(Path.Combine(link, "x")));
            Assert.Equal(RealPath.IdentityOf(dir), RealPath.IdentityOf(link));
            Assert.NotEqual(RealPath.IdentityOf(link), RealPath.IdentityOf(link, followLinks: false));
            Assert.DoesNotContain("~", RealPath.Of(_sandbox)!); // short names are expanded
        }
    }

    [Fact]
    public void CleanerRemovesOldTempItemsInTheRealTempFolderAndKeepsRefusedOnes()
    {
        var tag = Guid.NewGuid().ToString("N");
        var temp = Path.GetTempPath();
        var old = Path.Combine(temp, "headroom-test-old-" + tag);
        var fresh = Path.Combine(temp, "headroom-test-fresh-" + tag);
        try
        {
            foreach (var dir in new[] { old, fresh })
            {
                Directory.CreateDirectory(dir);
                File.WriteAllBytes(Path.Combine(dir, "blob.bin"), new byte[2_000_000]);
            }
            AgeTree(old, TimeSpan.FromDays(10));
            var scanned = new TempFilesScanner(temp).Scan().Items.Where(i => i.Name.EndsWith(tag, StringComparison.Ordinal)).ToList();
            var item = Assert.Single(scanned);
            Assert.Equal(Path.GetFileName(old), item.Name);

            var guard = SafetyGuard.Standard([], new Locations(home: MakeDir("home")));
            var result = new Cleaner(guard, new FakeBin()).Clean([item, new CleanableItem(CategoryId.TempFiles, fresh, "fresh", null, 1, null)]);
            Assert.Equal(1, result.CleanedCount);
            Assert.Single(result.Failures);
            Assert.False(Directory.Exists(old));
            Assert.True(File.Exists(Path.Combine(fresh, "blob.bin"))); // a refused item stays on disk
        }
        finally
        {
            foreach (var dir in new[] { old, fresh }) try { Directory.Delete(dir, true); } catch { }
        }
    }

    [Fact]
    public void TempItemWithARecentlyChangedDeepFileIsSkippedAndRefused()
    {
        var temp = MakeDir("T");
        var item = MakeDir("T/tmp.deep", 2_000_000);
        MakeDir("T/tmp.deep/a/b/c");
        AgeTree(item, TimeSpan.FromDays(10));
        var guard = SafetyGuard.Standard([], new Locations(home: MakeDir("home"), temp: temp));
        Assert.Single(new TempFilesScanner(temp).Scan().Items);
        guard.Validate(item, CategoryId.TempFiles);

        // Something deep inside is written to: the item is in use again.
        File.WriteAllText(Path.Combine(item, "a", "b", "c", "log.txt"), "x");
        Directory.SetLastWriteTime(Path.Combine(item, "a", "b", "c"), DateTime.Now.AddDays(-10));
        Assert.Empty(new TempFilesScanner(temp).Scan().Items);
        Assert.Equal(SafetyProblem.RecentlyUsed, Assert.Throws<SafetyException>(() => guard.Validate(item, CategoryId.TempFiles)).Problem);
    }

    [Fact]
    public void TempTreeWalkGivesUpAtItsLimit()
    {
        var item = MakeDir("T/tmp.many");
        for (var i = 0; i < 10; i++) MakeFile($"T/tmp.many/f{i}", 16);
        AgeTree(item, TimeSpan.FromDays(10));
        Assert.NotNull(TempFilesScanner.LastTouched(item));
        Assert.Null(TempFilesScanner.LastTouched(item, limit: 5)); // too big to check means in use
    }

    [Fact]
    public void VenvCreatedInAProjectRootIsNotAnEnvironment()
    {
        // `python -m venv .` in a project: the layout is there, but so is the project.
        var project = MakeVenv("proj");
        MakeFile("proj/requirements.txt", 16);
        MakeFile("proj/app.py", 16);
        Assert.False(SafetyGuard.IsPythonEnvironment(project));
        Assert.Empty(new ProjectScanner([_sandbox]).Scan().PythonEnvs.Items);
        Assert.Equal(SafetyProblem.UnexpectedName,
            Assert.Throws<SafetyException>(() => SafetyGuard.WithRoots(_sandbox).Validate(project, CategoryId.PythonEnvs)).Problem);
    }

    [Fact]
    public void EnvironmentTopLevelMayHoldOnlyKnownEntries()
    {
        var env = MakeVenv("a/.venv");
        foreach (var folder in new[] { "Include", "share", "etc" }) MakeDir("a/.venv/" + folder);
        foreach (var file in new[] { ".gitignore", "CACHEDIR.TAG" }) MakeFile("a/.venv/" + file, 16);
        Assert.True(SafetyGuard.IsPythonEnvironment(env));
        MakeFile("a/.venv/README.md", 16);
        Assert.False(SafetyGuard.IsPythonEnvironment(env));
    }

    [Fact]
    public void WatchedFoldersSeeThroughPathSpellings()
    {
        var home = MakeDir("home");
        var documents = MakeDir("home/Documents");
        MakeDir("home/x");
        Assert.False(WatchedFolders.IsAllowed(home + Path.DirectorySeparatorChar, home), "trailing separator");
        Assert.False(WatchedFolders.IsAllowed(Path.Combine(documents, ".."), home), "Documents/..");
        Assert.False(WatchedFolders.IsAllowed(Path.Combine(home, "x", ".."), home), "x/..");
        Assert.False(WatchedFolders.IsAllowed(@"\\?\" + documents, home), @"\\?\ prefix");
        Assert.False(WatchedFolders.IsAllowed(@"\\.\" + documents, home), @"\\.\ prefix");
        var linkToHome = Path.Combine(_sandbox, "link-to-home");
        Directory.CreateSymbolicLink(linkToHome, home);
        Assert.False(WatchedFolders.IsAllowed(linkToHome, home), "a link to home");
        if (OperatingSystem.IsWindows())
        {
            Assert.False(WatchedFolders.IsAllowed(documents.ToUpperInvariant(), home), "letter case");
            Assert.False(WatchedFolders.IsAllowed(Path.Combine(linkToHome, "Documents"), home), "through a linked parent");
            Assert.False(WatchedFolders.IsAllowed(Path.Combine(linkToHome, "x"), home), "anything through a linked parent");
            // The runner's temp folder is often written with a short name (RUNNER~1): both spellings are the same folder.
            var longHome = RealPath.Of(home)!;
            Assert.False(WatchedFolders.IsAllowed(home, longHome), "short spelling against long home");
            Assert.False(WatchedFolders.IsAllowed(longHome, home), "long spelling against short home");
            Assert.False(WatchedFolders.IsAllowed(Path.Combine(longHome, "Documents"), home));
        }
    }

    [Fact]
    public void WatchedFoldersRefusePersonalCategoryAndProjectFolders()
    {
        var home = MakeDir("home");
        foreach (var name in new[] { "Pictures", "Music", "Videos", "OneDrive", "OneDrive - Contoso", "AppData", "AppData/Local", "AppData/Roaming", ".cache" })
            Assert.False(WatchedFolders.IsAllowed(MakeDir("home/" + name), home), name);
        Assert.True(WatchedFolders.IsAllowed(MakeDir("home/.cache/tool"), home));

        var temp = Path.GetTempPath();
        Assert.False(WatchedFolders.IsAllowed(temp, home), "%TEMP%");
        Assert.False(WatchedFolders.IsAllowed(Directory.GetParent(SafetyGuard.Normalize(temp))!.FullName, home), "contains %TEMP%");

        var projects = MakeDir("projects");
        var app = MakeDir("projects/app");
        Assert.False(WatchedFolders.IsAllowed(projects, home, [app]), "contains a project folder");
        Assert.False(WatchedFolders.IsAllowed(app, home, [app]), "is a project folder");
        Assert.True(WatchedFolders.IsAllowed(MakeDir("projects/app/.build-cache"), home, [app]));
        var child = MakeDir("projects/app/src", 1024);
        var guard = SafetyGuard.Standard([app], new Locations(home: home), [app]);
        Assert.Throws<SafetyException>(() => guard.Validate(child, CategoryId.WatchedFolders));
        Assert.False(WatchedFolders.IsAllowed(Path.Combine(_sandbox, "missing"), home), "a missing folder");
    }

    [Fact]
    public void NestedWatchedFolderIsNeverAnItem()
    {
        var home = MakeDir("home");
        var outer = MakeDir("outer");
        var inner = MakeDir("outer/inner", 6_000_000);
        var plan = new ScanPlan([], new FakeBin(), new Locations(home: home), [outer, inner]);
        Assert.Equal(["blob.bin"], plan.Scan([CategoryId.WatchedFolders])[0].Items.Select(i => i.Name));
        var guard = SafetyGuard.Standard([], new Locations(home: home), [outer, inner]);
        Assert.Equal(SafetyProblem.IsWatchedFolder, Assert.Throws<SafetyException>(() => guard.Validate(inner, CategoryId.WatchedFolders)).Problem);
    }

    [Fact]
    public void GuardRefusesDotAndDotDotItems()
    {
        var watched = MakeDir("watched/sub");
        var guard = SafetyGuard.Standard([], new Locations(home: MakeDir("home")), [watched]);
        foreach (var name in new[] { "..", "." })
            Assert.Throws<SafetyException>(() => guard.Validate(watched + Path.DirectorySeparatorChar + name, CategoryId.WatchedFolders));
        Assert.True(Directory.Exists(watched));
    }

    [Fact]
    public void GuardRefusesALinkBetweenTheRootAndTheItem()
    {
        var projects = MakeDir("projects");
        MakeDir("projects/real/node_modules", 1024);
        var alias = Path.Combine(projects, "alias");
        Directory.CreateSymbolicLink(alias, Path.Combine(projects, "real"));
        var e = Assert.Throws<SafetyException>(() =>
            SafetyGuard.WithRoots(projects).Validate(Path.Combine(alias, "node_modules"), CategoryId.NodeModules));
        Assert.Equal(SafetyProblem.Link, e.Problem);
        Assert.True(Directory.Exists(Path.Combine(projects, "real", "node_modules")));
    }

    [Fact]
    public void GuardRefusesItemsWhoseRootBecameALinkAfterItWasBuilt()
    {
        var root = MakeDir("R");
        var item = MakeDir("R/x", 1024);
        var guard = new SafetyGuard(new Dictionary<CategoryId, Scope> { [CategoryId.WatchedFolders] = new([root], DirectChildOnly: true) });
        guard.Validate(item, CategoryId.WatchedFolders);

        // The root is swapped for a link to the very same folder: the parent still matches, but the root changed.
        var moved = Path.Combine(_sandbox, "R-moved");
        Directory.Move(root, moved);
        Directory.CreateSymbolicLink(root, moved);
        Assert.Equal(SafetyProblem.RootChanged, Assert.Throws<SafetyException>(() => guard.Validate(item, CategoryId.WatchedFolders)).Problem);

        if (OperatingSystem.IsWindows())
        {
            // The root is replaced by another folder: nothing in it was ever in scope.
            Directory.Delete(root);
            var replacement = MakeDir("R/x", 1024);
            Assert.Throws<SafetyException>(() => guard.Validate(replacement, CategoryId.WatchedFolders));
        }
        Assert.True(File.Exists(Path.Combine(moved, "x", "blob.bin")));
    }

    [Fact]
    public void GuardRefusesARootThatIsALinkWhenBuilt()
    {
        var real = MakeDir("real");
        MakeDir("real/x", 1024);
        var link = Path.Combine(_sandbox, "link");
        Directory.CreateSymbolicLink(link, real);
        var guard = new SafetyGuard(new Dictionary<CategoryId, Scope> { [CategoryId.WatchedFolders] = new([link], DirectChildOnly: true) });
        Assert.Equal(SafetyProblem.RootChanged,
            Assert.Throws<SafetyException>(() => guard.Validate(Path.Combine(link, "x"), CategoryId.WatchedFolders)).Problem);
        Assert.True(Directory.Exists(Path.Combine(real, "x")));
    }

    [Fact]
    public void CleanerChecksEachItemAgainJustBeforeRemovingIt()
    {
        var home = MakeDir("home");
        var watched = MakeDir("watched");
        MakeDir("watched/a", 6_000_000);
        MakeDir("watched/b", 6_000_000);
        var important = MakeDir("important", 1024);
        var items = new ScanPlan([], new FakeBin(), new Locations(home: home), [watched]).Scan([CategoryId.WatchedFolders])[0].Items;
        Assert.Equal(["a", "b"], items.Select(i => i.Name).OrderBy(n => n, StringComparer.Ordinal));

        // Between the scan and the click, b becomes a link to something that must not be removed.
        var b = Path.Combine(watched, "b");
        Directory.Delete(b, true);
        Directory.CreateSymbolicLink(b, important);

        var guard = SafetyGuard.Standard([], new Locations(home: home), [watched]);
        var result = new Cleaner(guard, new FakeBin()).Clean(items);
        Assert.Equal(1, result.CleanedCount);
        Assert.Single(result.Failures);
        Assert.False(Directory.Exists(Path.Combine(watched, "a")));
        Assert.True(File.Exists(Path.Combine(important, "blob.bin")));
    }

    // Policies

    [Fact]
    public void ScheduleRunsOncePerInterval()
    {
        var now = DateTime.Now;
        Assert.True(Schedule.AutoCleanDue(null, now));
        Assert.False(Schedule.AutoCleanDue(now.AddHours(-1), now));
        Assert.True(Schedule.AutoCleanDue(now.AddHours(-21), now));
    }

    [Fact]
    public void SpaceLevelsAndWarnings()
    {
        const long gb = 1L << 30;
        Assert.Equal(SpaceLevel.Healthy, Space.Level(40 * gb, 15 * gb));
        Assert.Equal(SpaceLevel.Low, Space.Level(10 * gb, 15 * gb));
        Assert.Equal(SpaceLevel.Critical, Space.Level(5 * gb, 15 * gb));
        var now = DateTime.Now;
        Assert.False(Schedule.ShouldWarn(SpaceLevel.Healthy, null, now));
        Assert.True(Schedule.ShouldWarn(SpaceLevel.Low, null, now));
        Assert.False(Schedule.ShouldWarn(SpaceLevel.Low, now.AddMinutes(-10), now));
    }

    [Fact]
    public void HistoryPersistsAndSumsCurrentMonth()
    {
        var store = new HistoryStore(Path.Combine(_sandbox, "h", "history.json"), limit: 3);
        var now = DateTime.Now;
        store.Append(new HistoryEntry(now.AddDays(-90), "goTemp", 999, true));
        store.Append(new HistoryEntry(now, "nextBuild", 100, false));
        store.Append(new HistoryEntry(now, "goTemp", 50, true));
        var all = store.Append(new HistoryEntry(now, "goCache", 25, false, 3));
        Assert.Equal(3, all.Count);
        Assert.Equal(3, store.Load().Count);
        Assert.Equal(175, HistoryStore.FreedThisMonth(all, now));
        Assert.Equal(CategoryId.GoCache, store.Load()[0].CategoryId);
    }

    [Fact]
    public void SampleStoreSpacesAndExpiresSamples()
    {
        var store = new SampleStore(Path.Combine(_sandbox, "s", "samples.json"), TimeSpan.FromHours(1), TimeSpan.FromMinutes(10));
        var now = DateTime.Now;
        store.Record(1, now.AddHours(-2));
        store.Record(2, now.AddMinutes(-20));
        store.Record(3, now.AddMinutes(-17));
        var all = store.Record(4, now);
        Assert.Equal([2L, 4L], all.Select(s => s.Available));
    }

    [Fact]
    public void SpecIdsMatchMacStyle()
    {
        Assert.Equal("goTemp", CategoryId.GoTemp.SpecId());
        Assert.Equal("largeDownloads", CategoryId.LargeDownloads.SpecId());
        Assert.Equal(CategoryId.RecycleBin, Categories.FromSpecId("recycleBin"));
    }
}
