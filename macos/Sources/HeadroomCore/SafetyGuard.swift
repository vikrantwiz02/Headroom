import Darwin
import Foundation

public enum SafetyError: Error, Equatable, CustomStringConvertible {
    case symlink(String)
    case outsideAllowedRoots(String)
    case unexpectedName(String)
    case isRoot(String)
    case missing(String)
    case notAFile(String)
    case notOwned(String)
    case recentlyUsed(String)
    case otherVolume(String)
    case rootChanged(String)

    public var description: String {
        switch self {
        case .symlink(let p): "\(p) is a symbolic link, so it was skipped."
        case .outsideAllowedRoots(let p): "\(p) is outside the folders Headroom may clean, so it was skipped."
        case .unexpectedName(let p): "\(p) does not look like something this category cleans, so it was skipped."
        case .isRoot(let p): "\(p) is a folder Headroom watches, not something inside it, so it was skipped."
        case .missing(let p): "\(p) no longer exists."
        case .notAFile(let p): "\(p) is a folder, and only files are cleaned here, so it was skipped."
        case .notOwned(let p): "\(p) belongs to another user, so it was skipped."
        case .recentlyUsed(let p): "\(p) changed in the last day and may still be in use, so it was skipped."
        case .otherVolume(let p): "\(p) is a disk of its own or on another disk, so it was skipped."
        case .rootChanged(let p): "\(p) is in a folder that is a link or changed after Headroom checked it, so it was skipped."
        }
    }
}

/// Where items of one category may live. Roots are kept as given and compared by file identity,
/// so `/tmp`, `/private/tmp` and `/System/Volumes/Data/...` spellings all match.
public struct Scope: Sendable {
    public let roots: [URL]
    /// Items must sit directly inside one of the roots, not deeper.
    public let directChildOnly: Bool
    public let filesOnly: Bool

    public init(roots: [URL], directChildOnly: Bool = false, filesOnly: Bool = false) {
        self.roots = roots
        self.directChildOnly = directChildOnly
        self.filesOnly = filesOnly
    }
}

/// Fixed locations Headroom knows about.
public struct Locations: Sendable {
    public let home: URL
    public let temp: URL
    /// The temp folder every user shares (`/tmp`).
    public let sharedTemp: URL

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                temp: URL = URL(fileURLWithPath: NSTemporaryDirectory()),
                sharedTemp: URL = URL(fileURLWithPath: "/private/tmp")) {
        self.home = home
        self.temp = temp
        self.sharedTemp = sharedTemp
    }

    public var caches: URL { home.appendingPathComponent("Library/Caches") }
    public var toolCaches: URL { home.appendingPathComponent(".cache") }
    public var npm: URL { home.appendingPathComponent(".npm") }
    public var derivedData: URL { home.appendingPathComponent("Library/Developer/Xcode/DerivedData") }
    public var archives: URL { home.appendingPathComponent("Library/Developer/Xcode/Archives") }
    public var downloads: URL { home.appendingPathComponent("Downloads") }
}

/// A scope root as it was when the guard was built. Items are compared against this, not against whatever
/// the root path leads to at delete time, so swapping a root for a link or another folder cannot widen the scope.
struct RootSnapshot: Sendable {
    let path: String
    /// The root path itself (a link is not followed).
    let own: FileIdentity?
    /// The folder the root path leads to.
    let resolved: FileIdentity?
    let realPath: String?
    let wasLink: Bool

    init(_ url: URL) {
        path = url.path
        own = FileIdentity.of(path)
        resolved = FileIdentity.resolved(path)
        realPath = PathInfo.realPath(path)
        wasLink = PathInfo.isSymbolicLink(path)
    }

    /// Not a link, then or now, and still the same folder.
    var isUnchanged: Bool {
        !wasLink && own != nil && !PathInfo.isSymbolicLink(path) && FileIdentity.of(path) == own
    }
}

/// Last line of defence before anything is deleted. Every removal goes through `validate`.
public struct SafetyGuard: Sendable {
    public let scopes: [CategoryID: Scope]
    let snapshots: [CategoryID: [RootSnapshot]]

    /// Takes a snapshot of every root now; build the guard just before cleaning.
    public init(scopes: [CategoryID: Scope]) {
        self.scopes = scopes
        self.snapshots = scopes.mapValues { $0.roots.map(RootSnapshot.init) }
    }

    /// Same roots for every category. Used by tests and simple setups.
    public init(allowedRoots: [URL]) {
        let scope = Scope(roots: allowedRoots)
        self.init(scopes: Dictionary(uniqueKeysWithValues: CategoryID.allCases.map { ($0, scope) }))
    }

    /// The scopes the app uses: each category may only touch its own folders.
    /// Watched folders that `WatchedFolders.isAllowed` refuses are left out.
    public static func standard(projectRoots: [URL], watchedRoots: [URL] = [], locations: Locations = Locations()) -> SafetyGuard {
        let watched = watchedRoots.filter {
            WatchedFolders.isAllowed($0, home: locations.home, projectRoots: projectRoots,
                                     tempFolders: [locations.temp, locations.sharedTemp])
        }
        return SafetyGuard(scopes: [
            .goTemp: Scope(roots: [locations.temp], directChildOnly: true),
            .tempFiles: Scope(roots: [locations.temp, locations.sharedTemp], directChildOnly: true),
            .nextBuild: Scope(roots: projectRoots),
            .nodeModules: Scope(roots: projectRoots),
            .pythonEnvs: Scope(roots: projectRoots),
            .watchedFolders: Scope(roots: watched, directChildOnly: true),
            .goCache: Scope(roots: [locations.caches]),
            .goModules: Scope(roots: [locations.home]),
            .packageCaches: Scope(roots: [locations.npm, locations.caches]),
            .xcodeDerivedData: Scope(roots: [locations.derivedData], directChildOnly: true),
            .xcodeArchives: Scope(roots: [locations.archives], directChildOnly: true),
            .appCaches: Scope(roots: [locations.caches], directChildOnly: true),
            .toolCaches: Scope(roots: [locations.toolCaches], directChildOnly: true),
            .largeDownloads: Scope(roots: [locations.downloads], filesOnly: true),
        ])
    }

    /// Cache folders that belong to another category or to macOS itself.
    public static let reservedCacheNames: Set<String> = ["go-build", "pip", "ms-playwright", "ms-playwright-mcp",
                                                         "Homebrew", "app.headroom.Headroom"]

    /// Temp folder items that belong to macOS or to Headroom itself.
    public static let reservedTempNames: Set<String> = ["TemporaryItems", "app.headroom.Headroom"]

    public static func nameMatches(_ name: String, category: CategoryID) -> Bool {
        switch category {
        case .goTemp: name.hasPrefix("go-build") || name.hasPrefix("go-link-")
        case .tempFiles: !nameMatches(name, category: .goTemp) && !name.hasPrefix(".") && !name.hasPrefix("com.apple.")
            && !reservedTempNames.contains(name)
        // Any name: a Python environment is recognised by its pyvenv.cfg, and watched folders were chosen by the user.
        case .pythonEnvs, .watchedFolders: true
        case .nextBuild: name == ".next"
        case .nodeModules: name == "node_modules"
        case .goCache: name == "go-build"
        case .goModules: name == "mod"
        case .packageCaches: ["_cacache", "pip", "ms-playwright", "ms-playwright-mcp"].contains(name)
        case .appCaches: !name.hasPrefix("com.apple.") && !name.hasPrefix(".") && !reservedCacheNames.contains(name)
        case .xcodeDerivedData, .xcodeArchives, .toolCaches, .largeDownloads: !name.hasPrefix(".")
        }
    }

    public func validate(_ url: URL, category: CategoryID) throws {
        let path = url.path
        var status = stat()
        guard lstat(path, &status) == 0 else { throw SafetyError.missing(path) }
        if (status.st_mode & S_IFMT) == S_IFLNK { throw SafetyError.symlink(path) }
        let isDirectory = (status.st_mode & S_IFMT) == S_IFDIR
        let name = url.lastPathComponent
        // `.` and `..` name another folder (for `..`, the one holding the root), never an item.
        guard name != ".", name != "..", Self.nameMatches(name, category: category) else { throw SafetyError.unexpectedName(path) }
        if category == .pythonEnvs, !isDirectory || !Self.isPythonEnvironment(url) {
            throw SafetyError.unexpectedName(path)
        }
        guard let scope = scopes[category] else { throw SafetyError.outsideAllowedRoots(path) }
        if scope.filesOnly, isDirectory { throw SafetyError.notAFile(path) }

        // Compare what is on disk, not how the path is spelled, against the roots as they were when the guard was built.
        let item = FileIdentity(status)
        let roots = snapshots[category] ?? []
        if roots.contains(where: { $0.resolved == item }) { throw SafetyError.isRoot(path) }
        let matching: [RootSnapshot]
        if scope.directChildOnly {
            guard let parent = FileIdentity.resolved(url.deletingLastPathComponent().path) else {
                throw SafetyError.outsideAllowedRoots(path)
            }
            matching = roots.filter { $0.resolved == parent }
        } else {
            guard let real = PathInfo.realPath(path) else { throw SafetyError.missing(path) }
            matching = roots.filter { root in
                guard let realRoot = root.realPath else { return false }
                return real.hasPrefix(realRoot.hasSuffix("/") ? realRoot : realRoot + "/")
            }
        }
        guard !matching.isEmpty else { throw SafetyError.outsideAllowedRoots(path) }
        guard matching.contains(where: \.isUnchanged) else { throw SafetyError.rootChanged(path) }
        guard Self.isOnParentVolume(url) else { throw SafetyError.otherVolume(path) }

        if category == .tempFiles {
            // /private/tmp is shared, and the scan may be older than the click: check owner and age again.
            guard status.st_uid == getuid() else { throw SafetyError.notOwned(path) }
            let cutoff = Date().addingTimeInterval(-TempFilesScanner.defaultMinimumAge)
            guard let touched = TempFilesScanner.lastTouched(url, newerThan: cutoff), touched <= cutoff else {
                throw SafetyError.recentlyUsed(path)
            }
        }
    }

    /// False for a volume root (a disk, disk image or share mounted there) and for anything on another volume
    /// than the folder holding it, so removing an item never reaches into a mounted volume.
    /// Both checks are needed: the volumes of one APFS volume group (such as `/System/Volumes/Data`) share a device.
    public static func isOnParentVolume(_ url: URL) -> Bool {
        guard let item = FileIdentity.of(url.path),
              let parent = FileIdentity.resolved(url.deletingLastPathComponent().path),
              item.device == parent.device, item != parent else { return false }
        let fresh = URL(fileURLWithPath: url.path)
        return (try? fresh.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == false
    }

    /// Files or folders that make a folder a repository or a project, never a Python environment.
    public static let projectMarkers = [".git", ".hg", ".svn", "pyproject.toml", "setup.py", "setup.cfg",
                                        "package.json", "Cargo.toml", "go.mod"]

    /// Everything a venv or virtualenv may hold at its top level. Anything else means it is not one.
    public static let pythonEnvironmentEntries: Set<String> = ["bin", "lib", "lib64", "include", "share", "etc",
                                                               "Scripts", "Lib", "Include", "pyvenv.cfg",
                                                               ".gitignore", "CACHEDIR.TAG"]

    /// True only for a real venv or virtualenv, so a project with a stray pyvenv.cfg is never offered or removed:
    /// a regular-file `pyvenv.cfg` (not a link) with a `home` key, `bin/python` or `bin/python3`,
    /// a `lib/python*/site-packages` folder, nothing at the top level outside `pythonEnvironmentEntries`,
    /// and none of `projectMarkers`. Links inside are never followed.
    public static func isPythonEnvironment(_ url: URL) -> Bool {
        // attributesOfItem does not follow a link in the last path component, so each level is checked on its own.
        func type(_ relative: String) -> FileAttributeType? {
            (try? FileManager.default.attributesOfItem(atPath: url.appendingPathComponent(relative).path))?[.type]
                as? FileAttributeType
        }
        guard type("pyvenv.cfg") == .typeRegular, pyvenvHasHome(url.appendingPathComponent("pyvenv.cfg")) else { return false }
        guard type("bin") == .typeDirectory, type("bin/python") != nil || type("bin/python3") != nil else { return false }
        guard type("lib") == .typeDirectory,
              let versions = try? FileManager.default.contentsOfDirectory(atPath: url.appendingPathComponent("lib").path),
              versions.contains(where: {
                  $0.hasPrefix("python") && type("lib/\($0)") == .typeDirectory
                      && type("lib/\($0)/site-packages") == .typeDirectory
              }) else { return false }
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: url.path),
              entries.allSatisfy(pythonEnvironmentEntries.contains) else { return false }
        return !projectMarkers.contains { type($0) != nil }
    }

    /// True when the pyvenv.cfg has a line whose key is `home`, as every venv and virtualenv writes.
    static func pyvenvHasHome(_ file: URL) -> Bool {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.size] as? NSNumber,
              size.intValue <= 65_536, let data = try? Data(contentsOf: file),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text.split(whereSeparator: \.isNewline).contains { line in
            guard let equals = line.firstIndex(of: "=") else { return false }
            return line[..<equals].trimmingCharacters(in: .whitespaces) == "home"
        }
    }
}

/// Folders the user asks Headroom to watch. Every big item directly inside one may be removed,
/// so folders that would be dangerous to empty item by item are refused. Folders are compared by
/// file identity, so no spelling of a path (links, firmlinks, `..`, letter case) gets past the check.
public enum WatchedFolders {
    /// System and shared folders that are never watched.
    static let refusedSystemPaths = ["/", "/System", "/Library", "/Applications", "/Users", "/usr", "/bin", "/sbin",
                                     "/private", "/etc", "/var", "/private/var", "/private/etc", "/private/var/folders",
                                     "/opt", "/opt/homebrew", "/usr/local", "/Volumes", "/cores", "/dev", "/Library/Caches"]
    /// Folders in the home folder that are never watched.
    static let refusedHomeFolders = ["Documents", "Desktop", "Downloads", "Pictures", "Music", "Movies", "Public",
                                     "Library", "Library/Caches", ".cache"]

    /// False for:
    /// - links, missing folders, volume roots and folders on another volume than their parent;
    /// - folders the current user does not own, and folders that are, or are inside, a world-writable or sticky
    ///   folder such as `/private/tmp`, where other users can put things;
    /// - anything under `/System`, and anything under `~/Library` except inside a folder in `~/Library/Caches`;
    /// - `refusedSystemPaths` and `refusedHomeFolders`;
    /// - the home folder, a project folder, a temp folder, `~/.cache` or `~/Library/Caches`, or any folder containing one.
    public static func isAllowed(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser,
                                 projectRoots: [URL] = [], tempFolders: [URL] = TempFilesScanner.defaultDirectories) -> Bool {
        let path = url.path
        // A link is never followed.
        guard url.isFileURL, !path.isEmpty, !PathInfo.isSymbolicLink(path), PathInfo.isDirectory(path),
              let candidate = FileIdentity.resolved(path), let real = PathInfo.realPath(path),
              SafetyGuard.isOnParentVolume(URL(fileURLWithPath: real)) else { return false }
        if (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true { return false }

        let chain = PathInfo.selfAndAncestorStatuses(path)
        guard let own = chain.first, own.st_uid == getuid(),
              !chain.contains(where: { ($0.st_mode & (S_IWOTH | S_ISVTX)) != 0 }) else { return false }
        let ancestors = chain.map(FileIdentity.init)
        if let system = FileIdentity.resolved("/System"), ancestors.contains(system) { return false }
        if let library = FileIdentity.resolved(home.appendingPathComponent("Library").path), ancestors.contains(library) {
            // Only folders inside a folder in ~/Library/Caches, never Caches itself.
            guard let caches = FileIdentity.resolved(home.appendingPathComponent("Library/Caches").path),
                  ancestors.dropFirst().contains(caches), ancestors.first != caches else { return false }
        }

        let refused = (refusedSystemPaths + refusedHomeFolders.map { home.appendingPathComponent($0).path })
            .compactMap(FileIdentity.resolved)
        if refused.contains(candidate) { return false }

        let protected = [home, home.appendingPathComponent(".cache"), home.appendingPathComponent("Library/Caches")]
            + projectRoots + tempFolders
        return !protected.contains { PathInfo.selfAndAncestors($0.path).contains(candidate) }
    }
}
