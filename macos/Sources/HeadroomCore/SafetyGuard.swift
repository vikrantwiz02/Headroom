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
        }
    }
}

/// Where items of one category may live.
public struct Scope: Sendable {
    public let roots: [URL]
    /// Items must sit directly inside one of the roots, not deeper.
    public let directChildOnly: Bool
    public let filesOnly: Bool

    public init(roots: [URL], directChildOnly: Bool = false, filesOnly: Bool = false) {
        self.roots = roots.map { $0.resolvingSymlinksInPath().standardizedFileURL }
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

/// Last line of defence before anything is deleted. Every removal goes through `validate`.
public struct SafetyGuard: Sendable {
    public let scopes: [CategoryID: Scope]

    public init(scopes: [CategoryID: Scope]) {
        self.scopes = scopes
    }

    /// Same roots for every category. Used by tests and simple setups.
    public init(allowedRoots: [URL]) {
        let scope = Scope(roots: allowedRoots)
        self.scopes = Dictionary(uniqueKeysWithValues: CategoryID.allCases.map { ($0, scope) })
    }

    /// The scopes the app uses: each category may only touch its own folders.
    /// Watched folders that `WatchedFolders.isAllowed` refuses are left out.
    public static func standard(projectRoots: [URL], watchedRoots: [URL] = [], locations: Locations = Locations()) -> SafetyGuard {
        let watched = watchedRoots.filter { WatchedFolders.isAllowed($0, home: locations.home) }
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
        guard let values = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey]) else {
            throw SafetyError.missing(path)
        }
        if values.isSymbolicLink == true { throw SafetyError.symlink(path) }
        guard Self.nameMatches(url.lastPathComponent, category: category) else { throw SafetyError.unexpectedName(path) }
        if category == .pythonEnvs, values.isDirectory != true || !Self.isPythonEnvironment(url) {
            throw SafetyError.unexpectedName(path)
        }
        guard let scope = scopes[category] else { throw SafetyError.outsideAllowedRoots(path) }
        if scope.filesOnly, values.isDirectory == true { throw SafetyError.notAFile(path) }

        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        if scope.roots.contains(where: { $0.path == resolved.path }) { throw SafetyError.isRoot(path) }
        let inside = scope.roots.contains { root in
            if scope.directChildOnly { return resolved.deletingLastPathComponent().path == root.path }
            return resolved.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
        }
        guard inside else { throw SafetyError.outsideAllowedRoots(path) }

        if category == .tempFiles {
            // /private/tmp is shared, and the scan may be older than the click: check owner and age again.
            guard ownerAccountID(url) == getuid() else { throw SafetyError.notOwned(path) }
            guard let touched = TempFilesScanner.lastTouched(url),
                  Date().timeIntervalSince(touched) >= TempFilesScanner.defaultMinimumAge else {
                throw SafetyError.recentlyUsed(path)
            }
        }
    }

    /// Files or folders that make a folder a repository or a project, never a Python environment.
    public static let projectMarkers = [".git", ".hg", ".svn", "pyproject.toml", "setup.py", "setup.cfg",
                                        "package.json", "Cargo.toml", "go.mod"]

    /// True only for a real venv or virtualenv, so a project with a stray pyvenv.cfg is never offered or removed:
    /// a regular-file `pyvenv.cfg` (not a link) with a `home` key, `bin/python` or `bin/python3`,
    /// a `lib/python*/site-packages` folder, and none of `projectMarkers`. Links inside are never followed.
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
/// so folders that would be dangerous to empty item by item are refused.
public enum WatchedFolders {
    /// System folders that are never watched (compared after resolving links, so `/etc` means `/private/etc`).
    static let refusedSystemPaths = ["/System", "/Library", "/Applications", "/Users", "/usr", "/bin", "/private",
                                     "/sbin", "/etc", "/var", "/opt", "/Volumes", "/cores", "/dev"]
    /// Folders in the home folder that are never watched.
    static let refusedHomeFolders = ["Documents", "Desktop", "Downloads", "Library"]

    /// False for the file system root, any volume root, the home folder, any folder that contains it,
    /// system folders, the home folder's Documents, Desktop, Downloads and Library, and links.
    public static func isAllowed(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> Bool {
        guard url.isFileURL, !url.path.isEmpty else { return false }
        // A link is never followed.
        if let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
           attributes[.type] as? FileAttributeType == .typeSymbolicLink { return false }
        if (try? url.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true { return false }

        let path = canonical(url)
        let homePath = canonical(home)
        if path == "/" || path == homePath || homePath.hasPrefix(path + "/") { return false }
        let refused = refusedSystemPaths.map { canonical(URL(fileURLWithPath: $0)) }
            + refusedHomeFolders.map { canonical(home.appendingPathComponent($0)) }
        return !refused.contains(path)
    }

    /// Absolute path with links resolved where it exists, lower-cased because the disk is usually case-insensitive.
    static func canonical(_ url: URL) -> String {
        var path = url.standardizedFileURL.path
        if let resolved = realpath(path, nil) {
            path = String(cString: resolved)
            free(resolved)
        }
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path.lowercased()
    }
}
