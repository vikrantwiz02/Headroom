namespace Headroom.Core;

public sealed class Cleaner(SafetyGuard guardrail, IRecycleBin bin)
{
    /// <summary>
    /// Cleans every item, continuing past failures. Caches are removed for good (a bin would not free
    /// any space); the user's own files go to the Recycle Bin.
    /// </summary>
    public CleanResult Clean(IEnumerable<CleanableItem> items)
    {
        var result = new CleanResult();
        foreach (var item in items)
        {
            try
            {
                switch (item.Action)
                {
                    case ActionKind.Remove:
                        guardrail.Validate(item.Path, item.Category);
                        RemoveTree(item.Path);
                        result.FreedBytes += item.Bytes;
                        break;
                    case ActionKind.MoveToRecycleBin:
                        guardrail.Validate(item.Path, item.Category);
                        bin.Send(item.Path);
                        result.TrashedBytes += item.Bytes;
                        break;
                    case ActionKind.RunCommand:
                        var output = Shell.Run(item.Command!, item.Arguments ?? []);
                        if (output.ExitCode != 0)
                        {
                            result.Failures.Add($"{item.Name}: {System.IO.Path.GetFileName(item.Command)} exited with status {output.ExitCode}.");
                            continue;
                        }
                        result.FreedBytes += item.Bytes;
                        break;
                    case ActionKind.EmptyRecycleBin:
                        bin.Empty();
                        result.FreedBytes += item.Bytes;
                        break;
                }
                result.CleanedCount++;
                result.CleanedIds.Add(item.Id);
            }
            catch (SafetyException e) { result.Failures.Add(e.Message); }
            catch (Exception e) { result.Failures.Add($"{item.Name}: {e.Message}"); }
        }
        return result;
    }

    /// <summary>Deletes a file or folder, clearing read-only flags that block deletion on Windows.</summary>
    static void RemoveTree(string path)
    {
        if (File.Exists(path))
        {
            File.SetAttributes(path, FileAttributes.Normal);
            File.Delete(path);
            return;
        }
        try
        {
            Directory.Delete(path, recursive: true);
        }
        catch (UnauthorizedAccessException)
        {
            var options = new EnumerationOptions { RecurseSubdirectories = true, IgnoreInaccessible = true, AttributesToSkip = FileAttributes.ReparsePoint };
            foreach (var file in new DirectoryInfo(path).EnumerateFiles("*", options))
            {
                try { file.Attributes = FileAttributes.Normal; } catch { }
            }
            Directory.Delete(path, recursive: true);
        }
    }
}

/// <summary>
/// Runs the right scanner for each category. Watched folders are taken as stored;
/// the ones <see cref="WatchedFolders.IsAllowed"/> refuses are not scanned.
/// </summary>
public sealed class ScanPlan(IReadOnlyList<string> projectRoots, IRecycleBin bin, Locations? locations = null, IReadOnlyList<string>? watchedRoots = null)
{
    readonly Locations _l = locations ?? new Locations();
    readonly IReadOnlyList<string> _watched = watchedRoots ?? [];

    /// <summary>Categories scanned together. Project folders are walked once for three categories.</summary>
    public static readonly CategoryId[][] Groups =
    [
        [CategoryId.GoTemp], [CategoryId.GoCache], [CategoryId.GoModules], [CategoryId.PackageCaches], [CategoryId.TempFiles],
        [CategoryId.AppCaches], [CategoryId.ToolCaches], [CategoryId.RecycleBin], [CategoryId.LargeDownloads], [CategoryId.WatchedFolders],
        [CategoryId.NextBuild, CategoryId.NodeModules, CategoryId.PythonEnvs],
    ];

    public static CategoryId[] GroupFor(CategoryId id) => Groups.First(g => g.Contains(id));

    public IReadOnlyList<CategoryScan> Scan(CategoryId[] group)
    {
        var tools = new ToolLocator(_l);
        return group[0] switch
        {
            CategoryId.GoTemp => [new GoTempScanner(_l.Temp).Scan()],
            CategoryId.GoCache => [new GoCacheScanner(tools, modules: false).Scan()],
            CategoryId.GoModules => [new GoCacheScanner(tools, modules: true).Scan()],
            CategoryId.PackageCaches => [new PackageCacheScanner(tools).Scan()],
            CategoryId.TempFiles => [new TempFilesScanner(_l.Temp).Scan()],
            CategoryId.AppCaches => [new AppCacheScanner([_l.LocalAppData, _l.RoamingAppData]).Scan()],
            CategoryId.ToolCaches => [new ChildFolderScanner(CategoryId.ToolCaches, _l.ToolCaches).Scan()],
            CategoryId.RecycleBin => [new RecycleBinScanner(bin).Scan()],
            CategoryId.LargeDownloads => [new LargeFileScanner(_l.Downloads).Scan()],
            CategoryId.WatchedFolders => [WatchedScan()],
            _ => ProjectScan(),
        };
    }

    CategoryScan[] ProjectScan()
    {
        var (next, modules, envs) = new ProjectScanner(projectRoots).Scan();
        return [next, modules, envs];
    }

    /// <summary>
    /// Every file or folder of 5 MB or more directly inside an allowed watched folder, each listed once.
    /// A watched folder nested in another is never listed as an item.
    /// </summary>
    CategoryScan WatchedScan()
    {
        var roots = _watched.Where(r => WatchedFolders.IsAllowed(r, _l.Home, projectRoots)).ToList();
        var rootIds = roots.Select(r => RealPath.IdentityOf(r)).OfType<string>().ToHashSet();
        var seen = new HashSet<string>();
        var items = roots
            .SelectMany(r => new ChildFolderScanner(CategoryId.WatchedFolders, r, includeFiles: true).Scan().Items)
            .Where(i => RealPath.IdentityOf(i.Path, followLinks: false) is { } id && !rootIds.Contains(id) && seen.Add(id))
            .ToList();
        return new CategoryScan(CategoryId.WatchedFolders, items);
    }
}
