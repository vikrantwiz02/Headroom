namespace Headroom.Core;

/// <summary>How much the app may do on its own for a category.</summary>
public enum Tier
{
    /// <summary>Always safe; cleaned on a schedule without asking.</summary>
    Automatic,
    /// <summary>Safe but costs a rebuild; cleaned when the user clicks.</summary>
    OneClick,
    /// <summary>Costs a reinstall or holds the user's own files; the user picks items and confirms.</summary>
    Review,
}

/// <summary>Category IDs match spec/categories.md and the macOS app.</summary>
public enum CategoryId
{
    GoTemp,
    NextBuild,
    GoCache,
    GoModules,
    PackageCaches,
    TempFiles,
    NodeModules,
    PythonEnvs,
    AppCaches,
    ToolCaches,
    RecycleBin,
    LargeDownloads,
    WatchedFolders,
}

public static class Categories
{
    public static readonly CategoryId[] All = Enum.GetValues<CategoryId>();

    public static Tier Tier(this CategoryId id) => id switch
    {
        CategoryId.GoTemp => Core.Tier.Automatic,
        CategoryId.NextBuild or CategoryId.GoCache or CategoryId.GoModules or CategoryId.PackageCaches or CategoryId.TempFiles => Core.Tier.OneClick,
        _ => Core.Tier.Review,
    };

    /// <summary>The ID used in spec files and history, e.g. "goTemp".</summary>
    public static string SpecId(this CategoryId id) => char.ToLowerInvariant(id.ToString()[0]) + id.ToString()[1..];

    public static CategoryId? FromSpecId(string specId) =>
        All.Cast<CategoryId?>().FirstOrDefault(c => c!.Value.SpecId() == specId);

    public static string Title(this CategoryId id) => id switch
    {
        CategoryId.GoTemp => "Go build leftovers",
        CategoryId.NextBuild => "Next.js build output",
        CategoryId.GoCache => "Go build cache",
        CategoryId.GoModules => "Go module downloads",
        CategoryId.PackageCaches => "Package caches",
        CategoryId.TempFiles => "Old temp files",
        CategoryId.NodeModules => "node_modules folders",
        CategoryId.PythonEnvs => "Python environments",
        CategoryId.AppCaches => "App caches",
        CategoryId.ToolCaches => "Tool caches",
        CategoryId.RecycleBin => "Recycle Bin",
        CategoryId.LargeDownloads => "Large downloads",
        CategoryId.WatchedFolders => "Folders you choose",
        _ => id.ToString(),
    };

    public static string Summary(this CategoryId id) => id switch
    {
        CategoryId.GoTemp => "Left behind by stopped Go builds and tests",
        CategoryId.NextBuild => ".next folders in your projects",
        CategoryId.GoCache => "Compiled Go packages",
        CategoryId.GoModules => "Source of Go dependencies",
        CategoryId.PackageCaches => "npm, pnpm, Scoop, pip, Yarn, NuGet, Playwright",
        CategoryId.TempFiles => "Temp files untouched for a week",
        CategoryId.NodeModules => "Installed JavaScript dependencies",
        CategoryId.PythonEnvs => "venv folders in your projects",
        CategoryId.AppCaches => "Files apps keep to load faster",
        CategoryId.ToolCaches => @"Caches in %USERPROFILE%\.cache",
        CategoryId.RecycleBin => "Deleted files still taking space",
        CategoryId.LargeDownloads => "Files over 100 MB in Downloads",
        CategoryId.WatchedFolders => "Big items in the folders you watch",
        _ => "",
    };

    public static string Consequence(this CategoryId id) => id switch
    {
        CategoryId.GoTemp => "Nothing uses these any more.",
        CategoryId.NextBuild => "Recreated on your next `next build` or `next dev`.",
        CategoryId.GoCache => "Recreated on your next Go build, which runs slower once.",
        CategoryId.GoModules => "Downloaded again on your next Go build.",
        CategoryId.PackageCaches => "Downloaded again the next time a tool needs them.",
        CategoryId.TempFiles => "Apps create new temp files when they need them.",
        CategoryId.NodeModules => "Run npm, pnpm or yarn install before working in that project again.",
        CategoryId.PythonEnvs => "Create it again and reinstall its packages before working in that project.",
        CategoryId.AppCaches => "Apps rebuild them; quit an app first for the cleanest result.",
        CategoryId.ToolCaches => "Tools download or rebuild them when needed.",
        CategoryId.RecycleBin => "Those files can no longer be restored.",
        CategoryId.LargeDownloads => "Moved to the Recycle Bin, so you can still restore them.",
        CategoryId.WatchedFolders => "Removed for good. Only watch folders whose contents can be recreated.",
        _ => "",
    };
}

public enum ActionKind
{
    /// <summary>Permanently remove the file or folder (after a safety check).</summary>
    Remove,
    /// <summary>Send to the Recycle Bin (after a safety check). Used for the user's own files.</summary>
    MoveToRecycleBin,
    /// <summary>Run a tool that cleans its own cache, e.g. <c>go clean -cache</c>.</summary>
    RunCommand,
    /// <summary>Empty the Recycle Bin on every drive.</summary>
    EmptyRecycleBin,
}

public sealed record CleanableItem(
    CategoryId Category,
    string Path,
    string Name,
    string? Detail,
    long Bytes,
    DateTime? LastUsed,
    ActionKind Action = ActionKind.Remove,
    string? Command = null,
    string[]? Arguments = null)
{
    public string Id => Path;
}

public sealed class CategoryScan
{
    public CategoryScan(CategoryId id, IEnumerable<CleanableItem> items)
    {
        Id = id;
        Items = items.OrderByDescending(i => i.Bytes).ToList();
    }

    public CategoryId Id { get; }
    public IReadOnlyList<CleanableItem> Items { get; }
    public long TotalBytes => Items.Sum(i => i.Bytes);
}

public sealed class CleanResult
{
    /// <summary>Space given back to the disk right away.</summary>
    public long FreedBytes { get; set; }
    /// <summary>Space moved to the Recycle Bin; it comes back when the bin is emptied.</summary>
    public long TrashedBytes { get; set; }
    public int CleanedCount { get; set; }
    public HashSet<string> CleanedIds { get; } = new(StringComparer.OrdinalIgnoreCase);
    public List<string> Failures { get; } = new();

    public void Merge(CleanResult other)
    {
        FreedBytes += other.FreedBytes;
        TrashedBytes += other.TrashedBytes;
        CleanedCount += other.CleanedCount;
        CleanedIds.UnionWith(other.CleanedIds);
        Failures.AddRange(other.Failures);
    }
}
