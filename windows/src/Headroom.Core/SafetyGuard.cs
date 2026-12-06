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

    /// <summary>
    /// The scopes the app uses: each category may only touch its own folders.
    /// Watched folders that <see cref="WatchedFolders.IsAllowed"/> refuses are left out.
    /// </summary>
    public static SafetyGuard Standard(IReadOnlyList<string> projectRoots, Locations? locations = null, IReadOnlyList<string>? watchedRoots = null)
    {
        var l = locations ?? new Locations();
        var watched = (watchedRoots ?? []).Where(r => WatchedFolders.IsAllowed(r, l.Home)).ToList();
        return new SafetyGuard(new Dictionary<CategoryId, Scope>
        {
            [CategoryId.GoTemp] = new([l.Temp], DirectChildOnly: true),
            [CategoryId.NextBuild] = new(projectRoots),
            [CategoryId.NodeModules] = new(projectRoots),
            [CategoryId.PythonEnvs] = new(projectRoots),
            [CategoryId.WatchedFolders] = new(watched, DirectChildOnly: true),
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
        // Any name: a Python environment is recognised by its pyvenv.cfg, and watched folders were chosen by the user.
        CategoryId.PythonEnvs or CategoryId.WatchedFolders => true,
        CategoryId.RecycleBin => false,
        _ => false,
    };

    /// <summary>Files or folders that make a folder a repository or a project, never a Python environment.</summary>
    public static readonly string[] ProjectMarkers =
        [".git", ".hg", ".svn", "pyproject.toml", "setup.py", "setup.cfg", "package.json", "Cargo.toml", "go.mod"];

    /// <summary>
    /// True only for a real venv or virtualenv, so a project with a stray pyvenv.cfg is never offered or removed:
    /// a regular-file <c>pyvenv.cfg</c> (not a link) with a <c>home</c> key, <c>Scripts\python.exe</c>,
    /// a <c>Lib\site-packages</c> folder, and none of <see cref="ProjectMarkers"/>. Links inside are never followed.
    /// </summary>
    public static bool IsPythonEnvironment(string folder)
    {
        try
        {
            var marker = new FileInfo(System.IO.Path.Combine(folder, "pyvenv.cfg"));
            if (!marker.Exists || IsLink(marker) || marker.Length > 65_536) return false;
            if (!File.ReadLines(marker.FullName).Any(HasHomeKey)) return false;

            var scripts = new DirectoryInfo(System.IO.Path.Combine(folder, "Scripts"));
            if (!IsRealDirectory(scripts) || !PathExists(System.IO.Path.Combine(scripts.FullName, "python.exe"))) return false;
            var lib = new DirectoryInfo(System.IO.Path.Combine(folder, "Lib"));
            var sitePackages = new DirectoryInfo(System.IO.Path.Combine(folder, "Lib", "site-packages"));
            if (!IsRealDirectory(lib) || !IsRealDirectory(sitePackages)) return false;

            return !ProjectMarkers.Any(m => PathExists(System.IO.Path.Combine(folder, m)));
        }
        catch { return false; }
    }

    /// <summary>A pyvenv.cfg line such as <c>home = C:\Python312</c>; whitespace around <c>=</c> is allowed.</summary>
    static bool HasHomeKey(string line)
    {
        var equals = line.IndexOf('=');
        return equals > 0 && line[..equals].Trim() == "home";
    }

    static bool IsLink(FileSystemInfo info) => info.Attributes.HasFlag(FileAttributes.ReparsePoint) || info.LinkTarget != null;

    static bool IsRealDirectory(DirectoryInfo info) => info.Exists && !IsLink(info);

    /// <summary>True when anything is at the path, including a link, without following it.</summary>
    static bool PathExists(string path) => File.Exists(path) || Directory.Exists(path) || new FileInfo(path).LinkTarget != null;

    public static string Normalize(string path) =>
        System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(path));

    public void Validate(string path, CategoryId category)
    {
        FileSystemInfo info = Directory.Exists(path) ? new DirectoryInfo(path) : new FileInfo(path);
        if (!info.Exists) throw new SafetyException(SafetyProblem.Missing, path);
        if (info.Attributes.HasFlag(FileAttributes.ReparsePoint) || info.LinkTarget != null)
            throw new SafetyException(SafetyProblem.Link, path);
        if (!NameMatches(info.Name, category)) throw new SafetyException(SafetyProblem.UnexpectedName, path);
        if (category == CategoryId.PythonEnvs && (info is not DirectoryInfo || !IsPythonEnvironment(path)))
            throw new SafetyException(SafetyProblem.UnexpectedName, path);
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

/// <summary>
/// Folders the user asks Headroom to watch. Every big item directly inside one may be removed,
/// so folders that would be dangerous to empty item by item are refused.
/// </summary>
public static class WatchedFolders
{
    /// <summary>Folders in the profile folder that are never watched.</summary>
    static readonly string[] RefusedProfileFolders = ["Documents", "Desktop", "Downloads", "AppData"];

    /// <summary>
    /// False for a drive or file system root, the profile folder, any folder that contains it, Windows, Program Files
    /// and ProgramData, the profile's Documents, Desktop, Downloads and AppData folders, and links.
    /// </summary>
    public static bool IsAllowed(string path, string? home = null)
    {
        string full;
        try
        {
            if (string.IsNullOrWhiteSpace(path)) return false;
            full = SafetyGuard.Normalize(path);
            // A link or junction is never followed.
            var info = new DirectoryInfo(full);
            if (info.Exists && (info.Attributes.HasFlag(FileAttributes.ReparsePoint) || info.LinkTarget != null)) return false;
        }
        catch { return false; }

        var root = System.IO.Path.GetPathRoot(full);
        if (string.IsNullOrEmpty(root) || Same(full, SafetyGuard.Normalize(root))) return false;
        var parent = System.IO.Path.GetDirectoryName(full);
        if (parent != null && Same(parent, SafetyGuard.Normalize(root))
            && System.IO.Path.GetFileName(full).StartsWith("Program Files", StringComparison.OrdinalIgnoreCase)) return false;

        var profile = SafetyGuard.Normalize(home ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        if (Same(full, profile) || profile.StartsWith(full + System.IO.Path.DirectorySeparatorChar, StringComparison.OrdinalIgnoreCase)) return false;
        return !Refused(profile).Any(r => Same(full, r));
    }

    static IEnumerable<string> Refused(string profile)
    {
        var paths = RefusedProfileFolders.Select(n => System.IO.Path.Combine(profile, n)).ToList();
        paths.Add(System.IO.Path.Combine(profile, "AppData", "Local"));
        paths.Add(System.IO.Path.Combine(profile, "AppData", "Roaming"));
        if (OperatingSystem.IsWindows()) paths.AddRange([@"C:\Windows", @"C:\Users", @"C:\ProgramData"]);
        Environment.SpecialFolder[] special =
        [
            Environment.SpecialFolder.Windows, Environment.SpecialFolder.ProgramFiles, Environment.SpecialFolder.ProgramFilesX86,
            Environment.SpecialFolder.CommonApplicationData, Environment.SpecialFolder.UserProfile, Environment.SpecialFolder.MyDocuments,
            Environment.SpecialFolder.DesktopDirectory, Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolder.ApplicationData,
        ];
        paths.AddRange(special.Select(f => Environment.GetFolderPath(f)));
        return paths.Where(p => p.Length > 0).Select(SafetyGuard.Normalize);
    }

    static bool Same(string a, string b) => string.Equals(a, b, StringComparison.OrdinalIgnoreCase);
}

/// <summary>The Windows Recycle Bin, behind an interface so the core stays testable anywhere.</summary>
public interface IRecycleBin
{
    /// <summary>Total size and item count of the Recycle Bin on all drives.</summary>
    (long Bytes, long Count) Query();
    void Empty();
    void Send(string path);
}
