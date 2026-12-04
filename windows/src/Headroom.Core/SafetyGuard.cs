namespace Headroom.Core;

public enum SafetyProblem { Link, OutsideAllowedFolders, UnexpectedName, IsWatchedFolder, Missing, NotAFile, ProtectedLocation }

public sealed class SafetyException(SafetyProblem problem, string path) : Exception(Describe(problem, path))
{
    public SafetyProblem Problem { get; } = problem;
    public string ItemPath { get; } = path;

    static string Describe(SafetyProblem problem, string path) => problem switch
    {
        SafetyProblem.Link => $"{path} is a link or junction, so it was skipped.",
        SafetyProblem.OutsideAllowedFolders => $"{path} is outside the folders Headroom may clean, so it was skipped.",
        SafetyProblem.UnexpectedName => $"{path} does not look like something this category cleans, so it was skipped.",
        SafetyProblem.IsWatchedFolder => $"{path} is a folder Headroom watches, not something inside it, so it was skipped.",
        SafetyProblem.Missing => $"{path} no longer exists.",
        SafetyProblem.NotAFile => $"{path} is a folder, and only files are cleaned here, so it was skipped.",
        SafetyProblem.ProtectedLocation => $"{path} belongs to Windows itself, so it was skipped.",
        _ => path,
    };
}

/// <summary>Where items of one category may live.</summary>
public sealed record Scope(IReadOnlyList<string> Roots, bool DirectChildOnly = false, bool FilesOnly = false);

/// <summary>Fixed locations Headroom knows about. Overridable for tests.</summary>
public sealed class Locations
{
    public Locations(string? home = null, string? temp = null, string? localAppData = null, string? roamingAppData = null, string? downloads = null)
    {
        Home = home ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile);
        Temp = temp ?? System.IO.Path.GetTempPath();
        LocalAppData = localAppData ?? Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData);
        RoamingAppData = roamingAppData ?? Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData);
        Downloads = downloads ?? System.IO.Path.Combine(Home, "Downloads");
    }

    public string Home { get; }
    public string Temp { get; }
    public string LocalAppData { get; }
    public string RoamingAppData { get; }
    public string Downloads { get; }
    public string ToolCaches => System.IO.Path.Combine(Home, ".cache");
}

/// <summary>Last line of defence before anything is deleted. Every removal goes through <see cref="Validate"/>.</summary>
public sealed class SafetyGuard
{
    public static readonly StringComparison PathComparison =
        OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;

    /// <summary>Folder names apps use for disposable caches.</summary>
    public static readonly HashSet<string> AppCacheNames = new(StringComparer.OrdinalIgnoreCase)
    {
        "Cache", "Code Cache", "GPUCache", "ShaderCache", "CachedData", "DawnCache", "GrShaderCache", "DawnGraphiteCache", "DawnWebGPUCache",
    };

    /// <summary>Path segments app caches may never be under.</summary>
    static readonly string[] ProtectedSegments = { @"\Microsoft\Windows\", @"\Packages\", "/Microsoft/Windows/", "/Packages/" };

    public SafetyGuard(IReadOnlyDictionary<CategoryId, Scope> scopes) => Scopes = scopes;

    /// <summary>Same roots for every category. Used by tests and simple setups.</summary>
    public static SafetyGuard WithRoots(params string[] roots) =>
        new(Categories.All.ToDictionary(c => c, _ => new Scope(roots)));

    /// <summary>The scopes the app uses: each category may only touch its own folders.</summary>
    public static SafetyGuard Standard(IReadOnlyList<string> projectRoots, Locations? locations = null)
    {
        var l = locations ?? new Locations();
        return new SafetyGuard(new Dictionary<CategoryId, Scope>
        {
            [CategoryId.GoTemp] = new([l.Temp], DirectChildOnly: true),
            [CategoryId.NextBuild] = new(projectRoots),
            [CategoryId.NodeModules] = new(projectRoots),
            [CategoryId.GoCache] = new([l.LocalAppData]),
            [CategoryId.GoModules] = new([l.Home]),
            [CategoryId.PackageCaches] = new([l.LocalAppData]),
            [CategoryId.TempFiles] = new([l.Temp], DirectChildOnly: true),
            [CategoryId.AppCaches] = new([l.LocalAppData, l.RoamingAppData]),
            [CategoryId.ToolCaches] = new([l.ToolCaches], DirectChildOnly: true),
            [CategoryId.LargeDownloads] = new([l.Downloads], FilesOnly: true),
        });
    }

    public IReadOnlyDictionary<CategoryId, Scope> Scopes { get; }

    static bool IsGoTemp(string name) =>
        name.StartsWith("go-build", StringComparison.Ordinal) || name.StartsWith("go-link-", StringComparison.Ordinal);

    public static bool NameMatches(string name, CategoryId category) => category switch
    {
        CategoryId.GoTemp => IsGoTemp(name),
        CategoryId.NextBuild => name == ".next",
        CategoryId.NodeModules => name == "node_modules",
        CategoryId.GoCache => name == "go-build",
        CategoryId.GoModules => name == "mod",
        CategoryId.PackageCaches => name is "_cacache" or "Cache" or "ms-playwright",
        CategoryId.TempFiles => !IsGoTemp(name) && !name.StartsWith('.'),
        CategoryId.AppCaches => AppCacheNames.Contains(name),
        CategoryId.ToolCaches or CategoryId.LargeDownloads => !name.StartsWith('.'),
        CategoryId.RecycleBin => false,
        _ => false,
    };

    public static string Normalize(string path) =>
        System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(path));

    public void Validate(string path, CategoryId category)
    {
        FileSystemInfo info = Directory.Exists(path) ? new DirectoryInfo(path) : new FileInfo(path);
        if (!info.Exists) throw new SafetyException(SafetyProblem.Missing, path);
        if (info.Attributes.HasFlag(FileAttributes.ReparsePoint) || info.LinkTarget != null)
            throw new SafetyException(SafetyProblem.Link, path);
        if (!NameMatches(info.Name, category)) throw new SafetyException(SafetyProblem.UnexpectedName, path);
        if (!Scopes.TryGetValue(category, out var scope)) throw new SafetyException(SafetyProblem.OutsideAllowedFolders, path);
        if (scope.FilesOnly && info is DirectoryInfo) throw new SafetyException(SafetyProblem.NotAFile, path);

        var full = Normalize(path);
        if (category == CategoryId.AppCaches && ProtectedSegments.Any(s => full.Contains(s, StringComparison.OrdinalIgnoreCase)))
            throw new SafetyException(SafetyProblem.ProtectedLocation, path);

        var roots = scope.Roots.Select(Normalize).ToList();
        if (roots.Any(r => string.Equals(r, full, PathComparison))) throw new SafetyException(SafetyProblem.IsWatchedFolder, path);
        var inside = roots.Any(root => scope.DirectChildOnly
            ? string.Equals(System.IO.Path.GetDirectoryName(full), root, PathComparison)
            : full.StartsWith(root + System.IO.Path.DirectorySeparatorChar, PathComparison));
        if (!inside) throw new SafetyException(SafetyProblem.OutsideAllowedFolders, path);
    }
}

/// <summary>The Windows Recycle Bin, behind an interface so the core stays testable anywhere.</summary>
public interface IRecycleBin
{
    /// <summary>Total size and item count of the Recycle Bin on all drives.</summary>
    (long Bytes, long Count) Query();
    void Empty();
    void Send(string path);
}
