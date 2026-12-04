import Foundation

public enum SafetyError: Error, Equatable, CustomStringConvertible {
    case symlink(String)
    case outsideAllowedRoots(String)
    case unexpectedName(String)
    case isRoot(String)
    case missing(String)
    case notAFile(String)

    public var description: String {
        switch self {
        case .symlink(let p): "\(p) is a symbolic link, so it was skipped."
        case .outsideAllowedRoots(let p): "\(p) is outside the folders Headroom may clean, so it was skipped."
        case .unexpectedName(let p): "\(p) does not look like something this category cleans, so it was skipped."
        case .isRoot(let p): "\(p) is a folder Headroom watches, not something inside it, so it was skipped."
        case .missing(let p): "\(p) no longer exists."
        case .notAFile(let p): "\(p) is a folder, and only files are cleaned here, so it was skipped."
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

    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser,
                temp: URL = URL(fileURLWithPath: NSTemporaryDirectory())) {
        self.home = home
        self.temp = temp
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
    public static func standard(projectRoots: [URL], locations: Locations = Locations()) -> SafetyGuard {
        SafetyGuard(scopes: [
            .goTemp: Scope(roots: [locations.temp], directChildOnly: true),
            .nextBuild: Scope(roots: projectRoots),
            .nodeModules: Scope(roots: projectRoots),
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

    public static func nameMatches(_ name: String, category: CategoryID) -> Bool {
        switch category {
        case .goTemp: name.hasPrefix("go-build") || name.hasPrefix("go-link-")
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
        guard let scope = scopes[category] else { throw SafetyError.outsideAllowedRoots(path) }
        if scope.filesOnly, values.isDirectory == true { throw SafetyError.notAFile(path) }

        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        if scope.roots.contains(where: { $0.path == resolved.path }) { throw SafetyError.isRoot(path) }
        let inside = scope.roots.contains { root in
            if scope.directChildOnly { return resolved.deletingLastPathComponent().path == root.path }
            return resolved.path.hasPrefix(root.path.hasSuffix("/") ? root.path : root.path + "/")
        }
        guard inside else { throw SafetyError.outsideAllowedRoots(path) }
    }
}
