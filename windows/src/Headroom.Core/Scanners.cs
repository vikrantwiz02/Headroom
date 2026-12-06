namespace Headroom.Core;

static class Fs
{
    public static bool IsRealDirectory(string path)
    {
        try
        {
            var info = new DirectoryInfo(path);
            return info.Exists && !info.Attributes.HasFlag(FileAttributes.ReparsePoint);
        }
        catch { return false; }
    }

    public static DateTime? Modified(string path)
    {
        try
        {
            if (Directory.Exists(path)) return Directory.GetLastWriteTime(path);
            if (File.Exists(path)) return File.GetLastWriteTime(path);
        }
        catch { }
        return null;
    }

    /// <summary>Newest modification among a folder and its direct children: cheap and close enough.</summary>
    public static DateTime? LastUsed(string path)
    {
        var dates = new List<DateTime?> { Modified(path) };
        try { dates.AddRange(new DirectoryInfo(path).EnumerateFileSystemInfos().Take(200).Select(i => (DateTime?)i.LastWriteTime)); }
        catch { }
        return dates.Where(d => d.HasValue).Max();
    }

    public static bool IsRealFile(string path)
    {
        try
        {
            var info = new FileInfo(path);
            return info.Exists && !info.Attributes.HasFlag(FileAttributes.ReparsePoint);
        }
        catch { return false; }
    }

    public static IEnumerable<string> Children(string path)
    {
        try { return Directory.EnumerateFileSystemEntries(path).ToList(); }
        catch { return []; }
    }
}

/// <summary>Folders that interrupted <c>go build</c> / <c>go test</c> runs leave in the temp folder.</summary>
public sealed class GoTempScanner(string tempDirectory, TimeSpan? minimumAge = null)
{
    readonly TimeSpan _minimumAge = minimumAge ?? TimeSpan.FromHours(24);

    public CategoryScan Scan(DateTime? now = null)
    {
        var at = now ?? DateTime.Now;
        var items = Fs.Children(tempDirectory)
            .Where(p => SafetyGuard.NameMatches(System.IO.Path.GetFileName(p), CategoryId.GoTemp) && Fs.IsRealDirectory(p))
            .Select(p => (Path: p, Modified: Fs.Modified(p)))
            .Where(x => x.Modified is { } m && at - m >= _minimumAge)
            .Select(x => new CleanableItem(CategoryId.GoTemp, x.Path, System.IO.Path.GetFileName(x.Path), null,
                                           DirectorySize.Of(x.Path), x.Modified));
        return new CategoryScan(CategoryId.GoTemp, items);
    }
}

/// <summary>Go's build or module cache, cleaned by Go itself so it stays consistent.</summary>
public sealed class GoCacheScanner(ToolLocator tools, bool modules)
{
    public CategoryScan Scan()
    {
        var id = modules ? CategoryId.GoModules : CategoryId.GoCache;
        var go = tools.Find("go");
        if (go == null) return new CategoryScan(id, []);
        var path = modules
            ? System.IO.Path.Combine(tools.Locations.Home, "go", "pkg", "mod")
            : System.IO.Path.Combine(tools.Locations.LocalAppData, "go-build");
        try
        {
            var output = Shell.Run(go, ["env", modules ? "GOMODCACHE" : "GOCACHE"], TimeSpan.FromSeconds(20));
            var text = output.Text.Trim();
            if (output.ExitCode == 0 && text.Length > 0 && text != "off") path = text;
        }
        catch { }
        if (!Fs.IsRealDirectory(path)) return new CategoryScan(id, []);
        var bytes = DirectorySize.Of(path);
        if (bytes == 0) return new CategoryScan(id, []);
        var item = new CleanableItem(id, path, modules ? "Go module cache" : "Go build cache", path, bytes, Fs.Modified(path),
                                     ActionKind.RunCommand, go, ["clean", modules ? "-modcache" : "-cache"]);
        return new CategoryScan(id, [item]);
    }
}

/// <summary>Download caches of package managers. Each tool rebuilds its cache when needed.</summary>
public sealed class PackageCacheScanner(ToolLocator tools)
{
    public CategoryScan Scan()
    {
        var l = tools.Locations;
        var items = new List<CleanableItem>();

        void AddDirectory(string path, string name)
        {
            if (!Fs.IsRealDirectory(path)) return;
            var bytes = DirectorySize.Of(path);
            if (bytes > 0) items.Add(new CleanableItem(CategoryId.PackageCaches, path, name, path, bytes, Fs.Modified(path)));
        }

        void AddCommand(string tool, string[] args, string sizeOf, string name)
        {
            var exe = tools.Find(tool);
            if (exe == null || !Fs.IsRealDirectory(sizeOf)) return;
            var bytes = DirectorySize.Of(sizeOf);
            if (bytes > 0)
                items.Add(new CleanableItem(CategoryId.PackageCaches, sizeOf, name, sizeOf, bytes, Fs.Modified(sizeOf),
                                            ActionKind.RunCommand, exe, args));
        }

        AddDirectory(System.IO.Path.Combine(l.LocalAppData, "npm-cache", "_cacache"), "npm download cache");
        AddCommand("pnpm", ["store", "prune"], System.IO.Path.Combine(l.LocalAppData, "pnpm", "store"), "pnpm store (unused packages)");
        AddCommand("scoop", ["cache", "rm", "*"], System.IO.Path.Combine(l.Home, "scoop", "cache"), "Scoop downloads");
        AddDirectory(System.IO.Path.Combine(l.LocalAppData, "pip", "Cache"), "pip download cache");
        AddDirectory(System.IO.Path.Combine(l.LocalAppData, "Yarn", "Cache"), "Yarn cache");
        AddDirectory(System.IO.Path.Combine(l.LocalAppData, "ms-playwright"), "Playwright browsers");
        AddCommand("dotnet", ["nuget", "locals", "http-cache", "--clear"], System.IO.Path.Combine(l.LocalAppData, "NuGet", "v3-cache"), "NuGet download cache");
        return new CategoryScan(CategoryId.PackageCaches, items);
    }
}

/// <summary>Entries in the temp folder in which nothing has changed for a while, however deep.</summary>
public sealed class TempFilesScanner(string tempDirectory, TimeSpan? minimumAge = null, long minimumBytes = 1_000_000)
{
    /// <summary>How long nothing in an item may have changed.</summary>
    public static readonly TimeSpan DefaultMinimumAge = TimeSpan.FromDays(7);

    readonly TimeSpan _minimumAge = minimumAge ?? DefaultMinimumAge;

    public CategoryScan Scan(DateTime? now = null)
    {
        var at = now ?? DateTime.Now;
        var items = new List<CleanableItem>();
        foreach (var path in Fs.Children(tempDirectory))
        {
            var name = System.IO.Path.GetFileName(path);
            if (!SafetyGuard.NameMatches(name, CategoryId.TempFiles)) continue;
            try
            {
                var attributes = File.GetAttributes(path);
                if (attributes.HasFlag(FileAttributes.ReparsePoint)) continue;
            }
            catch { continue; }
            var used = LastTouched(path, at - _minimumAge);
            if (used is not { } u || at - u < _minimumAge) continue;
            var bytes = DirectorySize.Of(path);
            if (bytes >= minimumBytes) items.Add(new CleanableItem(CategoryId.TempFiles, path, name, path, bytes, used));
        }
        return new CategoryScan(CategoryId.TempFiles, items);
    }

    /// <summary>
    /// Newest change anywhere in the item, however deep. Null when it cannot be read in full, holds a link or junction,
    /// or has more than <paramref name="limit"/> entries, so the item is treated as in use. With
    /// <paramref name="stopAfter"/>, the first change after that time is returned straight away.
    /// </summary>
    public static DateTime? LastTouched(string path, DateTime? stopAfter = null, int limit = 100_000)
    {
        try
        {
            if (File.Exists(path)) return File.GetLastWriteTime(path);
            var folder = new DirectoryInfo(path);
            if (!folder.Exists) return null;
            var newest = folder.LastWriteTime;
            if (newest > stopAfter) return newest;
            var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = false, AttributesToSkip = 0 };
            var count = 0;
            foreach (var entry in folder.EnumerateFileSystemInfos("*", options))
            {
                if (++count > limit || RealPath.IsLink(entry)) return null;
                if (entry.LastWriteTime > newest) newest = entry.LastWriteTime;
                if (newest > stopAfter) return newest;
            }
            return newest;
        }
        catch { return null; }
    }
}

/// <summary>Walks project folders once and finds <c>.next</c> output, <c>node_modules</c> and Python environments.</summary>
public sealed class ProjectScanner(IReadOnlyList<string> roots, int maxDepth = 7, TimeSpan? nextMinimumAge = null)
{
    readonly TimeSpan _nextMinimumAge = nextMinimumAge ?? TimeSpan.FromHours(2);

    static readonly HashSet<string> Skipped = new(StringComparer.OrdinalIgnoreCase)
    {
        ".git", "AppData", "target", "dist", "build", ".turbo", "__pycache__", ".gradle", "bin", "obj", ".cache",
    };

    /// <summary>Skipped too, but only after checking whether they are a Python environment.</summary>
    static readonly HashSet<string> PythonEnvNames = new(StringComparer.OrdinalIgnoreCase) { "venv", ".venv" };

    static readonly string[] Lockfiles = ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb", "package.json"];

    /// <summary>Project files whose changes count as using a Python environment, besides <c>requirements*.txt</c>.</summary>
    static readonly string[] PythonProjectFiles = ["pyproject.toml", "poetry.lock", "uv.lock", "Pipfile.lock"];

    public (CategoryScan Next, CategoryScan NodeModules, CategoryScan PythonEnvs) Scan(DateTime? now = null)
    {
        var at = now ?? DateTime.Now;
        var next = new List<CleanableItem>();
        var modules = new List<CleanableItem>();
        var envs = new List<CleanableItem>();
        var stack = new Stack<(string Path, int Depth)>();
        foreach (var root in roots.Where(Fs.IsRealDirectory)) stack.Push((root, 0));

        while (stack.Count > 0)
        {
            var (dir, depth) = stack.Pop();
            IEnumerable<DirectoryInfo> children;
            try { children = new DirectoryInfo(dir).EnumerateDirectories().ToList(); }
            catch { continue; }
            foreach (var child in children)
            {
                if (child.Attributes.HasFlag(FileAttributes.ReparsePoint)) continue;
                var project = dir;
                switch (child.Name)
                {
                    case ".next":
                        if (at - child.LastWriteTime < _nextMinimumAge) break;
                        next.Add(new CleanableItem(CategoryId.NextBuild, child.FullName, System.IO.Path.GetFileName(project), project,
                                                   DirectorySize.Of(child.FullName), child.LastWriteTime));
                        break;
                    case "node_modules":
                        var dates = Lockfiles.Select(f => Fs.Modified(System.IO.Path.Combine(project, f))).Append(child.LastWriteTime);
                        modules.Add(new CleanableItem(CategoryId.NodeModules, child.FullName, System.IO.Path.GetFileName(project), project,
                                                      DirectorySize.Of(child.FullName), dates.Where(d => d.HasValue).Max()));
                        break;
                    default:
                        if (Skipped.Contains(child.Name)) break;
                        if (SafetyGuard.IsPythonEnvironment(child.FullName))
                        {
                            envs.Add(new CleanableItem(CategoryId.PythonEnvs, child.FullName, $"{child.Name} in {System.IO.Path.GetFileName(project)}",
                                                       child.FullName, DirectorySize.Of(child.FullName), PythonLastUsed(child, project)));
                            break;
                        }
                        if (!PythonEnvNames.Contains(child.Name) && depth + 1 < maxDepth) stack.Push((child.FullName, depth + 1));
                        break;
                }
            }
        }
        return (new CategoryScan(CategoryId.NextBuild, next), new CategoryScan(CategoryId.NodeModules, modules),
                new CategoryScan(CategoryId.PythonEnvs, envs));
    }

    /// <summary>Newest of the environment folder, its pyvenv.cfg and the project's dependency files.</summary>
    static DateTime? PythonLastUsed(DirectoryInfo environment, string project)
    {
        var requirements = new List<string>();
        try { requirements.AddRange(Directory.EnumerateFiles(project, "requirements*.txt")); }
        catch { }
        return PythonProjectFiles.Select(f => System.IO.Path.Combine(project, f)).Concat(requirements)
            .Append(System.IO.Path.Combine(environment.FullName, "pyvenv.cfg"))
            .Select(Fs.Modified).Append(environment.LastWriteTime).Where(d => d.HasValue).Max();
    }
}

/// <summary>
/// Each folder directly inside a parent becomes one item, e.g. one per tool in ~/.cache.
/// With <c>includeFiles</c>, files directly inside are items too. Links are never listed.
/// </summary>
public sealed class ChildFolderScanner(CategoryId category, string parent, long minimumBytes = 5_000_000, bool includeFiles = false)
{
    public CategoryScan Scan()
    {
        var items = Fs.Children(parent)
            .Where(p => SafetyGuard.NameMatches(System.IO.Path.GetFileName(p), category)
                        && (Fs.IsRealDirectory(p) || (includeFiles && Fs.IsRealFile(p))))
            .Select(p => new CleanableItem(category, p, System.IO.Path.GetFileName(p), p, DirectorySize.Of(p), Fs.LastUsed(p)))
            .Where(i => i.Bytes >= minimumBytes);
        return new CategoryScan(category, items);
    }
}

/// <summary>Cache folders of apps (Chrome, Edge, VS Code, Discord, Slack...) in AppData.</summary>
public sealed class AppCacheScanner(IReadOnlyList<string> bases, int maxDepth = 5, long minimumBytes = 5_000_000)
{
    /// <summary>Top-level folders that are system-owned or already counted under package caches.</summary>
    static readonly HashSet<string> SkippedTop = new(StringComparer.OrdinalIgnoreCase)
    {
        "Packages", "Temp", "Headroom", "pip", "Yarn", "npm-cache", "pnpm", "go-build", "NuGet", "ms-playwright",
    };

    public CategoryScan Scan()
    {
        var items = new List<CleanableItem>();
        foreach (var root in bases.Where(Fs.IsRealDirectory))
        {
            var stack = new Stack<(string Path, int Depth)>();
            stack.Push((root, 0));
            while (stack.Count > 0)
            {
                var (dir, depth) = stack.Pop();
                IEnumerable<DirectoryInfo> children;
                try { children = new DirectoryInfo(dir).EnumerateDirectories().ToList(); }
                catch { continue; }
                foreach (var child in children)
                {
                    if (child.Attributes.HasFlag(FileAttributes.ReparsePoint)) continue;
                    if (depth == 0 && SkippedTop.Contains(child.Name)) continue;
                    if (depth == 1 && child.Name.Equals("Windows", StringComparison.OrdinalIgnoreCase)
                        && System.IO.Path.GetFileName(dir).Equals("Microsoft", StringComparison.OrdinalIgnoreCase)) continue;
                    if (SafetyGuard.AppCacheNames.Contains(child.Name))
                    {
                        var bytes = DirectorySize.Of(child.FullName);
                        if (bytes >= minimumBytes)
                        {
                            var owner = System.IO.Path.GetRelativePath(root, dir)
                                .Split(System.IO.Path.DirectorySeparatorChar)
                                .Where(s => s is not ("User Data" or "Default" or "." or "LocalCache"))
                                .Take(2);
                            var name = $"{string.Join(" ", owner)} · {child.Name}";
                            items.Add(new CleanableItem(CategoryId.AppCaches, child.FullName, name, child.FullName, bytes, Fs.LastUsed(child.FullName)));
                        }
                        continue;
                    }
                    if (depth + 1 < maxDepth) stack.Push((child.FullName, depth + 1));
                }
            }
        }
        return new CategoryScan(CategoryId.AppCaches, items);
    }
}

/// <summary>Big files in a folder the user fills by hand, such as Downloads.</summary>
public sealed class LargeFileScanner(string folder, long minimumBytes = 100_000_000, int maxDepth = 3)
{
    public CategoryScan Scan()
    {
        var items = new List<CleanableItem>();
        if (!Fs.IsRealDirectory(folder)) return new CategoryScan(CategoryId.LargeDownloads, items);
        var options = new EnumerationOptions
        {
            RecurseSubdirectories = true,
            MaxRecursionDepth = maxDepth,
            IgnoreInaccessible = true,
            AttributesToSkip = FileAttributes.ReparsePoint | FileAttributes.Hidden | FileAttributes.System,
        };
        foreach (var file in new DirectoryInfo(folder).EnumerateFiles("*", options))
        {
            if (file.Length < minimumBytes || !SafetyGuard.NameMatches(file.Name, CategoryId.LargeDownloads)) continue;
            var used = file.LastWriteTime > file.LastAccessTime ? file.LastWriteTime : file.LastAccessTime;
            items.Add(new CleanableItem(CategoryId.LargeDownloads, file.FullName, file.Name, file.DirectoryName, file.Length, used,
                                        ActionKind.MoveToRecycleBin));
        }
        return new CategoryScan(CategoryId.LargeDownloads, items);
    }
}

public sealed class RecycleBinScanner(IRecycleBin bin)
{
    public CategoryScan Scan()
    {
        try
        {
            var (bytes, count) = bin.Query();
            if (bytes <= 0) return new CategoryScan(CategoryId.RecycleBin, []);
            var item = new CleanableItem(CategoryId.RecycleBin, "shell:RecycleBinFolder", "Recycle Bin",
                                         $"{count} deleted {(count == 1 ? "item" : "items")} on all drives", bytes, null, ActionKind.EmptyRecycleBin);
            return new CategoryScan(CategoryId.RecycleBin, [item]);
        }
        catch { return new CategoryScan(CategoryId.RecycleBin, []); }
    }
}
