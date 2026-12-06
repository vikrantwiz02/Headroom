import Foundation

private func modificationDate(_ url: URL) -> Date? {
    (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
}

private func isDirectory(_ url: URL) -> Bool {
    let v = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
    return v?.isDirectory == true && v?.isSymbolicLink != true
}

private func isRegularFile(_ url: URL) -> Bool {
    let v = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
    return v?.isRegularFile == true && v?.isSymbolicLink != true
}

/// The user ID that owns the item itself (a link is not followed).
func ownerAccountID(_ url: URL) -> UInt32? {
    ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.ownerAccountID] as? NSNumber)?.uint32Value
}

/// Folders that interrupted `go build` / `go test` runs leave in the temp folder.
public struct GoTempScanner: Sendable {
    public let tempDirectory: URL
    public let minimumAge: TimeInterval

    public init(tempDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory()), minimumAge: TimeInterval = 24 * 3600) {
        self.tempDirectory = tempDirectory
        self.minimumAge = minimumAge
    }

    public func scan(now: Date = Date()) -> CategoryScan {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)) ?? []
        let items: [CleanableItem] = names.compactMap { name in
            guard SafetyGuard.nameMatches(name, category: .goTemp) else { return nil }
            let url = tempDirectory.appendingPathComponent(name)
            guard isDirectory(url), let modified = modificationDate(url),
                  now.timeIntervalSince(modified) >= minimumAge else { return nil }
            return CleanableItem(category: .goTemp, url: url, name: name,
                                 bytes: DirectorySize.allocatedBytes(of: url), lastUsed: modified)
        }
        return CategoryScan(id: .goTemp, items: items)
    }
}

/// Your own items in the temp folders that nothing has touched for a day. macOS clears `$TMPDIR` items
/// unused for about three days by itself, so a longer rule would never fire.
public struct TempFilesScanner: Sendable {
    public static let defaultMinimumAge: TimeInterval = 24 * 3600
    public static var defaultDirectories: [URL] {
        [URL(fileURLWithPath: NSTemporaryDirectory()), URL(fileURLWithPath: "/private/tmp")]
    }

    public let directories: [URL]
    public let minimumAge: TimeInterval
    public let minimumBytes: Int64
    /// Only items owned by this user are listed; `/private/tmp` is shared by every user.
    public let ownerID: UInt32

    public init(directories: [URL] = TempFilesScanner.defaultDirectories, minimumAge: TimeInterval = defaultMinimumAge,
                minimumBytes: Int64 = 1_000_000, ownerID: UInt32 = getuid()) {
        self.directories = directories
        self.minimumAge = minimumAge
        self.minimumBytes = minimumBytes
        self.ownerID = ownerID
    }

    public func scan(now: Date = Date()) -> CategoryScan {
        var seenDirectories = Set<FileIdentity>()
        var items: [CleanableItem] = []
        for directory in directories {
            guard let identity = FileIdentity.resolved(directory.path), seenDirectories.insert(identity).inserted else { continue }
            let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            for name in names where SafetyGuard.nameMatches(name, category: .tempFiles) {
                let url = directory.appendingPathComponent(name)
                guard isDirectory(url) || isRegularFile(url), ownerAccountID(url) == ownerID, SafetyGuard.isOnParentVolume(url),
                      let touched = Self.lastTouched(url, newerThan: now.addingTimeInterval(-minimumAge)),
                      now.timeIntervalSince(touched) >= minimumAge else { continue }
                let bytes = DirectorySize.allocatedBytes(of: url)
                guard bytes >= minimumBytes else { continue }
                items.append(CleanableItem(category: .tempFiles, url: url, name: name, detail: url.path,
                                           bytes: bytes, lastUsed: touched))
            }
        }
        return CategoryScan(id: .tempFiles, items: items)
    }

    /// Newest modification anywhere in the item, however deep. Nil when that cannot be read in full, when part of it
    /// is another volume, or when it holds more than `limit` entries, so the item is treated as in use and left alone.
    /// With `newerThan`, the walk stops at the first change after that date, which is enough to know the item is in use.
    public static func lastTouched(_ url: URL, limit: Int = 100_000, newerThan: Date? = nil) -> Date? {
        DirectorySize.newestModification(under: url, limit: limit, stopAfter: newerThan)
    }
}

/// Go's own build cache. Cleaned with `go clean -cache` so Go stays consistent.
public struct GoCacheScanner: Sendable {
    public let tools: ToolLocator

    public init(tools: ToolLocator = ToolLocator()) { self.tools = tools }

    public func scan() -> CategoryScan {
        guard let go = tools.find("go") else { return CategoryScan(id: .goCache, items: []) }
        var cache = tools.home.appendingPathComponent("Library/Caches/go-build")
        if let out = try? Shell.run(go, ["env", "GOCACHE"], path: tools.pathEnvironment, timeout: 20), out.status == 0 {
            let p = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty, p != "off" { cache = URL(fileURLWithPath: p) }
        }
        guard isDirectory(cache) else { return CategoryScan(id: .goCache, items: []) }
        let item = CleanableItem(category: .goCache, url: cache, name: "Go build cache", detail: cache.path,
                                 bytes: DirectorySize.allocatedBytes(of: cache), lastUsed: modificationDate(cache),
                                 action: .runCommand(executable: go, arguments: ["clean", "-cache"]))
        return CategoryScan(id: .goCache, items: [item])
    }
}

/// Download caches of package managers. Each tool rebuilds its cache when needed.
public struct PackageCacheScanner: Sendable {
    public let tools: ToolLocator

    public init(tools: ToolLocator = ToolLocator()) { self.tools = tools }

    public func scan() -> CategoryScan {
        let home = tools.home
        var items: [CleanableItem] = []

        func addDirectory(_ relative: String, _ name: String) {
            let url = home.appendingPathComponent(relative)
            guard isDirectory(url) else { return }
            let bytes = DirectorySize.allocatedBytes(of: url)
            guard bytes > 0 else { return }
            items.append(CleanableItem(category: .packageCaches, url: url, name: name, detail: url.path,
                                       bytes: bytes, lastUsed: modificationDate(url)))
        }

        func addCommand(_ tool: String, _ args: [String], sizeOf relative: String, _ name: String) {
            let url = home.appendingPathComponent(relative)
            guard let exe = tools.find(tool), isDirectory(url) else { return }
            let bytes = DirectorySize.allocatedBytes(of: url)
            guard bytes > 0 else { return }
            items.append(CleanableItem(category: .packageCaches, url: url, name: name, detail: url.path, bytes: bytes,
                                       lastUsed: modificationDate(url), action: .runCommand(executable: exe, arguments: args)))
        }

        addDirectory(".npm/_cacache", "npm download cache")
        addCommand("pnpm", ["store", "prune"], sizeOf: "Library/pnpm/store", "pnpm store (unused packages)")
        addCommand("brew", ["cleanup", "-s"], sizeOf: "Library/Caches/Homebrew", "Homebrew downloads")
        addDirectory("Library/Caches/pip", "pip download cache")
        addDirectory("Library/Caches/ms-playwright", "Playwright browsers")
        addDirectory("Library/Caches/ms-playwright-mcp", "Playwright MCP browsers")
        return CategoryScan(id: .packageCaches, items: items)
    }
}

/// Walks project folders once and finds `.next` build output, `node_modules` folders and Python environments.
public struct ProjectScanner: Sendable {
    public let roots: [URL]
    public let maxDepth: Int
    /// `.next` folders changed more recently than this are assumed to belong to a running dev server.
    public let nextMinimumAge: TimeInterval

    public init(roots: [URL], maxDepth: Int = 7, nextMinimumAge: TimeInterval = 2 * 3600) {
        self.roots = roots
        self.maxDepth = maxDepth
        self.nextMinimumAge = nextMinimumAge
    }

    static let skipped: Set<String> = [".git", "Library", "target", "dist", "build", ".turbo",
                                       "__pycache__", ".gradle", "Pods", "DerivedData", ".cache"]
    /// Skipped too, but only after checking whether they are a Python environment.
    static let pythonEnvNames: Set<String> = ["venv", ".venv"]
    static let lockfiles = ["package-lock.json", "pnpm-lock.yaml", "yarn.lock", "bun.lockb", "package.json"]
    /// Project files whose changes count as using a Python environment, besides `requirements*.txt`.
    static let pythonProjectFiles = ["pyproject.toml", "poetry.lock", "uv.lock", "Pipfile.lock"]

    public func scan(now: Date = Date()) -> (next: CategoryScan, nodeModules: CategoryScan, pythonEnvs: CategoryScan) {
        var nextItems: [CleanableItem] = []
        var moduleItems: [CleanableItem] = []
        var envItems: [CleanableItem] = []
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]

        for root in roots where isDirectory(root) {
            guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys,
                                                              options: [.skipsPackageDescendants]) else { continue }
            while let url = walker.nextObject() as? URL {
                let values = try? url.resourceValues(forKeys: Set(keys))
                guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
                if walker.level > maxDepth { walker.skipDescendants(); continue }

                let name = url.lastPathComponent
                let project = url.deletingLastPathComponent()
                switch name {
                case ".next":
                    walker.skipDescendants()
                    guard SafetyGuard.isOnParentVolume(url) else { continue }
                    let modified = values?.contentModificationDate
                    if let modified, now.timeIntervalSince(modified) < nextMinimumAge { continue }
                    nextItems.append(CleanableItem(category: .nextBuild, url: url, name: project.lastPathComponent,
                                                   detail: project.path, bytes: DirectorySize.allocatedBytes(of: url),
                                                   lastUsed: modified))
                case "node_modules":
                    walker.skipDescendants()
                    guard SafetyGuard.isOnParentVolume(url) else { continue }
                    let dates = [values?.contentModificationDate] + Self.lockfiles.map {
                        modificationDate(project.appendingPathComponent($0))
                    }
                    moduleItems.append(CleanableItem(category: .nodeModules, url: url, name: project.lastPathComponent,
                                                     detail: project.path, bytes: DirectorySize.allocatedBytes(of: url),
                                                     lastUsed: dates.compactMap { $0 }.max()))
                default:
                    if Self.skipped.contains(name) {
                        walker.skipDescendants()
                    } else if SafetyGuard.isPythonEnvironment(url) {
                        walker.skipDescendants()
                        guard SafetyGuard.isOnParentVolume(url) else { continue }
                        envItems.append(CleanableItem(category: .pythonEnvs, url: url,
                                                      name: "\(name) in \(project.lastPathComponent)",
                                                      detail: url.path, bytes: DirectorySize.allocatedBytes(of: url),
                                                      lastUsed: Self.pythonLastUsed(environment: url, project: project)))
                    } else if Self.pythonEnvNames.contains(name) {
                        walker.skipDescendants()
                    }
                }
            }
        }
        return (CategoryScan(id: .nextBuild, items: nextItems),
                CategoryScan(id: .nodeModules, items: moduleItems),
                CategoryScan(id: .pythonEnvs, items: envItems))
    }

    /// Newest of the environment folder, its pyvenv.cfg and the project's dependency files.
    static func pythonLastUsed(environment: URL, project: URL) -> Date? {
        let requirements = ((try? FileManager.default.contentsOfDirectory(atPath: project.path)) ?? [])
            .filter { $0.hasPrefix("requirements") && $0.hasSuffix(".txt") }
        let files = [environment, environment.appendingPathComponent("pyvenv.cfg")]
            + (pythonProjectFiles + requirements).map { project.appendingPathComponent($0) }
        return files.compactMap(modificationDate).max()
    }
}

/// Go's module download cache. Its files are read-only, so Go itself must remove it.
public struct GoModulesScanner: Sendable {
    public let tools: ToolLocator

    public init(tools: ToolLocator = ToolLocator()) { self.tools = tools }

    public func scan() -> CategoryScan {
        guard let go = tools.find("go") else { return CategoryScan(id: .goModules, items: []) }
        var cache = tools.home.appendingPathComponent("go/pkg/mod")
        if let out = try? Shell.run(go, ["env", "GOMODCACHE"], path: tools.pathEnvironment, timeout: 20), out.status == 0 {
            let p = out.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !p.isEmpty { cache = URL(fileURLWithPath: p) }
        }
        guard isDirectory(cache) else { return CategoryScan(id: .goModules, items: []) }
        let bytes = DirectorySize.allocatedBytes(of: cache)
        guard bytes > 0 else { return CategoryScan(id: .goModules, items: []) }
        let item = CleanableItem(category: .goModules, url: cache, name: "Go module cache", detail: cache.path,
                                 bytes: bytes, lastUsed: modificationDate(cache),
                                 action: .runCommand(executable: go, arguments: ["clean", "-modcache"]))
        return CategoryScan(id: .goModules, items: [item])
    }
}

/// Each folder directly inside `parent` becomes one item, e.g. one per app in ~/Library/Caches.
/// With `includeFiles`, files directly inside `parent` are items too. Links are never listed.
public struct ChildFolderScanner: Sendable {
    public let category: CategoryID
    public let parent: URL
    public let minimumBytes: Int64
    public let includeFiles: Bool

    public init(category: CategoryID, parent: URL, minimumBytes: Int64 = 5_000_000, includeFiles: Bool = false) {
        self.category = category
        self.parent = parent
        self.minimumBytes = minimumBytes
        self.includeFiles = includeFiles
    }

    public func scan() -> CategoryScan {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: parent.path)) ?? []
        let items: [CleanableItem] = names.compactMap { name in
            guard SafetyGuard.nameMatches(name, category: category) else { return nil }
            let url = parent.appendingPathComponent(name)
            guard isDirectory(url) || (includeFiles && isRegularFile(url)), SafetyGuard.isOnParentVolume(url) else { return nil }
            let bytes = DirectorySize.allocatedBytes(of: url)
            guard bytes >= minimumBytes else { return nil }
            return CleanableItem(category: category, url: url, name: Self.displayName(name, category: category),
                                 detail: url.path, bytes: bytes, lastUsed: Self.lastUsed(url))
        }
        return CategoryScan(id: category, items: items)
    }

    /// Xcode names DerivedData folders "Project-hash"; show just the project.
    static func displayName(_ name: String, category: CategoryID) -> String {
        guard category == .xcodeDerivedData, let dash = name.lastIndex(of: "-"),
              name.distance(from: dash, to: name.endIndex) > 20 else { return name }
        return String(name[..<dash])
    }

    /// Newest modification among the folder and its direct children, which is cheap and close enough.
    static func lastUsed(_ url: URL) -> Date? {
        let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return ([url] + children.prefix(200)).compactMap(modificationDate).max()
    }
}

/// Big files in a folder the user fills by hand, such as Downloads.
public struct LargeFileScanner: Sendable {
    public let category: CategoryID
    public let folder: URL
    public let minimumBytes: Int64
    public let maxDepth: Int

    public init(category: CategoryID = .largeDownloads, folder: URL, minimumBytes: Int64 = 100_000_000, maxDepth: Int = 3) {
        self.category = category
        self.folder = folder
        self.minimumBytes = minimumBytes
        self.maxDepth = maxDepth
    }

    public func scan() -> CategoryScan {
        let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey, .totalFileAllocatedSizeKey,
                                      .contentModificationDateKey, .contentAccessDateKey, .isPackageKey]
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: keys,
                                                          options: [.skipsHiddenFiles, .skipsPackageDescendants]) else {
            return CategoryScan(id: category, items: [])
        }
        var items: [CleanableItem] = []
        while let url = walker.nextObject() as? URL {
            if walker.level > maxDepth { walker.skipDescendants(); continue }
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true, v.isSymbolicLink != true,
                  let size = v.totalFileAllocatedSize, Int64(size) >= minimumBytes else { continue }
            let used = [v.contentModificationDate, v.contentAccessDate].compactMap { $0 }.max()
            items.append(CleanableItem(category: category, url: url, name: url.lastPathComponent,
                                       detail: url.deletingLastPathComponent().path, bytes: Int64(size),
                                       lastUsed: used, action: .moveToTrash))
        }
        return CategoryScan(id: category, items: items)
    }
}
