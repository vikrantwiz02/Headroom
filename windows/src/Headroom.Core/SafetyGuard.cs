namespace Headroom.Core;

public enum SafetyProblem { Link, OutsideAllowedFolders, UnexpectedName, IsWatchedFolder, Missing, NotAFile, ProtectedLocation, RecentlyUsed, RootChanged }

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
        SafetyProblem.RecentlyUsed => $"{path} changed recently and may still be in use, so it was skipped.",
        SafetyProblem.RootChanged => $"{path} is in a folder that is a link or changed after Headroom checked it, so it was skipped.",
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

    /// <summary>
    /// A scope root as it was when the guard was built. Items are compared against this, not against whatever the root
    /// path leads to at delete time, so swapping a root for a link or another folder cannot widen the scope.
    /// </summary>
    sealed record RootSnapshot(string Text, string? Real, string? Id, string? OwnId, bool WasLink)
    {
        public static RootSnapshot Take(string root)
        {
            string text;
            try { text = Normalize(root); }
            catch { text = root; }
            bool wasLink;
            try
            {
                var folder = new DirectoryInfo(text);
                wasLink = folder.Exists && RealPath.IsLink(folder);
            }
            catch { wasLink = true; }
            return new RootSnapshot(text, RealPath.Of(text), RealPath.IdentityOf(text), RealPath.IdentityOf(text, followLinks: false), wasLink);
        }

        /// <summary>Not a link, then or now, and still the same folder.</summary>
        public bool IsUnchanged()
        {
            if (WasLink || OwnId == null) return false;
            try
            {
                var folder = new DirectoryInfo(Text);
                return folder.Exists && !RealPath.IsLink(folder) && RealPath.IdentityOf(Text, followLinks: false) == OwnId;
            }
            catch { return false; }
        }
    }

    readonly Dictionary<CategoryId, List<RootSnapshot>> _snapshots;

    /// <summary>Takes a snapshot of every root now; build the guard just before cleaning.</summary>
    public SafetyGuard(IReadOnlyDictionary<CategoryId, Scope> scopes)
    {
        Scopes = scopes;
        _snapshots = scopes.ToDictionary(p => p.Key, p => p.Value.Roots.Select(RootSnapshot.Take).ToList());
    }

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
        var watched = (watchedRoots ?? []).Where(r => WatchedFolders.IsAllowed(r, l.Home, projectRoots)).ToList();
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

    /// <summary>Everything a venv or virtualenv may hold at its top level. Anything else means it is not one.</summary>
    public static readonly HashSet<string> PythonEnvironmentEntries = new(StringComparer.OrdinalIgnoreCase)
    {
        "bin", "lib", "lib64", "include", "share", "etc", "Scripts", "Lib", "Include", "pyvenv.cfg", ".gitignore", "CACHEDIR.TAG",
    };

    /// <summary>
    /// True only for a real venv or virtualenv, so a project with a stray pyvenv.cfg is never offered or removed:
    /// a regular-file <c>pyvenv.cfg</c> (not a link) with a <c>home</c> key, <c>Scripts\python.exe</c>,
    /// a <c>Lib\site-packages</c> folder, nothing at the top level outside <see cref="PythonEnvironmentEntries"/>,
    /// and none of <see cref="ProjectMarkers"/>. Links inside are never followed.
    /// </summary>
    public static bool IsPythonEnvironment(string folder)
    {
        try
        {
            var marker = new FileInfo(System.IO.Path.Combine(folder, "pyvenv.cfg"));
            if (!marker.Exists || RealPath.IsLink(marker) || marker.Length > 65_536) return false;
            if (!File.ReadLines(marker.FullName).Any(HasHomeKey)) return false;

            var scripts = new DirectoryInfo(System.IO.Path.Combine(folder, "Scripts"));
            if (!IsRealDirectory(scripts) || !PathExists(System.IO.Path.Combine(scripts.FullName, "python.exe"))) return false;
            var lib = new DirectoryInfo(System.IO.Path.Combine(folder, "Lib"));
            var sitePackages = new DirectoryInfo(System.IO.Path.Combine(folder, "Lib", "site-packages"));
            if (!IsRealDirectory(lib) || !IsRealDirectory(sitePackages)) return false;

            if (!new DirectoryInfo(folder).EnumerateFileSystemInfos().All(e => PythonEnvironmentEntries.Contains(e.Name))) return false;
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

    static bool IsRealDirectory(DirectoryInfo info) => info.Exists && !RealPath.IsLink(info);

    /// <summary>True when anything is at the path, including a link, without following it.</summary>
    static bool PathExists(string path) => File.Exists(path) || Directory.Exists(path) || new FileInfo(path).LinkTarget != null;

    public static string Normalize(string path) =>
        System.IO.Path.TrimEndingDirectorySeparator(System.IO.Path.GetFullPath(path));

    public void Validate(string path, CategoryId category)
    {
        FileSystemInfo info = Directory.Exists(path) ? new DirectoryInfo(path) : new FileInfo(path);
        if (!info.Exists) throw new SafetyException(SafetyProblem.Missing, path);
        if (RealPath.IsLink(info)) throw new SafetyException(SafetyProblem.Link, path);
        // `.` and `..` name another folder (for `..`, the one holding the root), never an item.
        var written = System.IO.Path.GetFileName(System.IO.Path.TrimEndingDirectorySeparator(path));
        if (written is "." or ".." || !NameMatches(info.Name, category)) throw new SafetyException(SafetyProblem.UnexpectedName, path);
        if (category == CategoryId.PythonEnvs && (info is not DirectoryInfo || !IsPythonEnvironment(path)))
            throw new SafetyException(SafetyProblem.UnexpectedName, path);
        if (!Scopes.TryGetValue(category, out var scope)) throw new SafetyException(SafetyProblem.OutsideAllowedFolders, path);
        if (scope.FilesOnly && info is DirectoryInfo) throw new SafetyException(SafetyProblem.NotAFile, path);

        // Compare what is on disk (final paths and file IDs), against the roots as they were when this guard was built.
        var full = Normalize(path);
        var real = RealPath.Of(full) ?? throw new SafetyException(SafetyProblem.Missing, path);
        if (category == CategoryId.AppCaches && ProtectedSegments.Any(segment =>
                full.Contains(segment, StringComparison.OrdinalIgnoreCase) || real.Contains(segment, StringComparison.OrdinalIgnoreCase)))
            throw new SafetyException(SafetyProblem.ProtectedLocation, path);

        var roots = _snapshots[category];
        var itemId = RealPath.IdentityOf(full, followLinks: false);
        if (roots.Any(r => RealPath.Same(r.Real, real) || (itemId != null && r.Id == itemId)))
            throw new SafetyException(SafetyProblem.IsWatchedFolder, path);
        var parentId = RealPath.IdentityOf(System.IO.Path.GetDirectoryName(full));
        var matching = roots.Where(r => scope.DirectChildOnly
                ? r.Id != null && r.Id == parentId
                : r.Real != null && RealPath.IsSameOrInside(real, r.Real, PathComparison))
            .ToList();
        if (matching.Count == 0) throw new SafetyException(SafetyProblem.OutsideAllowedFolders, path);
        if (!matching.Any(r => r.IsUnchanged())) throw new SafetyException(SafetyProblem.RootChanged, path);

        // No link, junction or mount point between the root (as configured) and the item.
        var matchedIds = matching.Select(r => r.Id).Where(id => id != null).ToHashSet();
        for (var dir = System.IO.Path.GetDirectoryName(full); ; dir = System.IO.Path.GetDirectoryName(dir))
        {
            if (dir == null) throw new SafetyException(SafetyProblem.OutsideAllowedFolders, path);
            if (matching.Any(r => string.Equals(r.Text, dir, PathComparison))) break;
            if (RealPath.IsLink(new DirectoryInfo(dir))) throw new SafetyException(SafetyProblem.Link, path);
            if (matchedIds.Contains(RealPath.IdentityOf(dir))) break;
        }

        if (category == CategoryId.TempFiles)
        {
            // The scan may be older than the click: check again that nothing inside changed.
            var cutoff = DateTime.Now - TempFilesScanner.DefaultMinimumAge;
            if (TempFilesScanner.LastTouched(full, cutoff) is not { } touched || touched > cutoff)
                throw new SafetyException(SafetyProblem.RecentlyUsed, path);
        }
    }
}

/// <summary>
/// Folders the user asks Headroom to watch. Every big item directly inside one may be removed,
/// so folders that would be dangerous to empty item by item are refused. Folders are compared by their final paths,
/// so short names, junctions and links cannot make a refused folder look like another one.
/// </summary>
public static class WatchedFolders
{
    /// <summary>Folders in the profile folder that are never watched.</summary>
    static readonly string[] RefusedProfileFolders = ["Documents", "Desktop", "Downloads", "Pictures", "Music", "Videos", "AppData", "OneDrive"];

    /// <summary>
    /// False for: <c>\\?\</c> and <c>\\.\</c> paths; missing folders; links or junctions, and folders with one above them;
    /// drive roots; <c>Program Files*</c> at a drive root; <c>OneDrive*</c> in the profile; Windows, Users, ProgramData,
    /// the profile's Documents, Desktop, Downloads, Pictures, Music, Videos and AppData; and the profile, a project folder,
    /// %TEMP%, %USERPROFILE%\.cache, %LOCALAPPDATA% or %APPDATA%, or any folder containing one.
    /// Ownership is not checked on Windows.
    /// </summary>
    public static bool IsAllowed(string path, string? home = null, IReadOnlyList<string>? projectRoots = null)
    {
        if (string.IsNullOrWhiteSpace(path)) return false;
        var written = path.Trim().Replace('/', '\\');
        if (written.StartsWith(@"\\?\", StringComparison.Ordinal) || written.StartsWith(@"\\.\", StringComparison.Ordinal)) return false;

        string real;
        try
        {
            var full = SafetyGuard.Normalize(path);
            var info = new DirectoryInfo(full);
            // A link or junction is never followed, here or in any folder above it.
            if (!info.Exists || RealPath.IsLink(info)) return false;
            if (OperatingSystem.IsWindows())
                for (var above = info.Parent; above != null; above = above.Parent)
                    if (RealPath.IsLink(above)) return false;
            real = RealPath.Of(full) ?? "";
        }
        catch { return false; }
        if (real.Length == 0) return false;

        var root = System.IO.Path.GetPathRoot(real);
        if (string.IsNullOrEmpty(root) || Same(real, SafetyGuard.Normalize(root))) return false;
        var parent = System.IO.Path.GetDirectoryName(real);
        var name = System.IO.Path.GetFileName(real);
        if (parent != null && Same(parent, SafetyGuard.Normalize(root))
            && name.StartsWith("Program Files", StringComparison.OrdinalIgnoreCase)) return false;

        var profile = Real(home ?? Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
        if (parent != null && Same(parent, profile) && name.StartsWith("OneDrive", StringComparison.OrdinalIgnoreCase)) return false;
        if (Refused(profile).Any(r => Same(real, r))) return false;
        return !Protected(profile, projectRoots ?? []).Any(p => RealPath.IsSameOrInside(p, real, StringComparison.OrdinalIgnoreCase));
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
            Environment.SpecialFolder.DesktopDirectory, Environment.SpecialFolder.MyPictures, Environment.SpecialFolder.MyMusic,
            Environment.SpecialFolder.MyVideos, Environment.SpecialFolder.LocalApplicationData, Environment.SpecialFolder.ApplicationData,
        ];
        paths.AddRange(special.Select(f => Environment.GetFolderPath(f)));
        string[] oneDrive = ["OneDrive", "OneDriveConsumer", "OneDriveCommercial"];
        paths.AddRange(oneDrive.Select(v => Environment.GetEnvironmentVariable(v) ?? ""));
        return paths.Where(p => p.Length > 0).Select(Real);
    }

    /// <summary>Folders that may not be watched, and that no watched folder may contain.</summary>
    static IEnumerable<string> Protected(string profile, IReadOnlyList<string> projectRoots)
    {
        string[] paths =
        [
            profile, System.IO.Path.Combine(profile, ".cache"), System.IO.Path.GetTempPath(),
            Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),
            Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
            Environment.GetFolderPath(Environment.SpecialFolder.ApplicationData),
        ];
        return paths.Concat(projectRoots).Where(p => !string.IsNullOrWhiteSpace(p)).Select(Real);
    }

    static string Real(string path)
    {
        try { return RealPath.Of(path) ?? SafetyGuard.Normalize(path); }
        catch { return path; }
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
