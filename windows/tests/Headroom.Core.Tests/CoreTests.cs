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
        var (next, modules) = new ProjectScanner([_sandbox]).Scan();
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
