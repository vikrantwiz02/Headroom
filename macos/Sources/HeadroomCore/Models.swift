import Foundation

/// How much the app may do on its own for a category.
public enum Tier: String, Sendable, CaseIterable {
    /// Always safe; cleaned on a schedule without asking.
    case automatic
    /// Safe but costs a rebuild; cleaned when the user clicks.
    case oneClick
    /// Costs a reinstall or holds the user's own files; the user picks items and confirms.
    case review

    public var title: String {
        switch self {
        case .automatic: "Cleans itself"
        case .oneClick: "Rebuilt automatically"
        case .review: "Review first"
        }
    }

    public var note: String {
        switch self {
        case .automatic: "Removed every day without asking"
        case .oneClick: "Your tools recreate these when needed"
        case .review: "You choose what goes"
        }
    }
}

public enum CategoryID: String, Sendable, CaseIterable, Codable, Hashable {
    case goTemp
    case nextBuild
    case goCache
    case goModules
    case packageCaches
    case xcodeDerivedData
    case tempFiles
    case nodeModules
    case pythonEnvs
    case appCaches
    case toolCaches
    case xcodeArchives
    case largeDownloads
    case watchedFolders

    public var tier: Tier {
        switch self {
        case .goTemp: .automatic
        case .nextBuild, .goCache, .goModules, .packageCaches, .xcodeDerivedData, .tempFiles: .oneClick
        case .nodeModules, .pythonEnvs, .appCaches, .toolCaches, .xcodeArchives, .largeDownloads, .watchedFolders: .review
        }
    }

    public var title: String {
        switch self {
        case .goTemp: "Go build leftovers"
        case .nextBuild: "Next.js build output"
        case .goCache: "Go build cache"
        case .goModules: "Go module downloads"
        case .packageCaches: "Package caches"
        case .xcodeDerivedData: "Xcode build data"
        case .tempFiles: "Old temp files"
        case .nodeModules: "node_modules folders"
        case .pythonEnvs: "Python environments"
        case .appCaches: "App caches"
        case .toolCaches: "Tool caches"
        case .xcodeArchives: "Xcode archives"
        case .largeDownloads: "Large downloads"
        case .watchedFolders: "Folders you choose"
        }
    }

    /// What the category holds, in a few words.
    public var summary: String {
        switch self {
        case .goTemp: "Left behind by stopped Go builds and tests"
        case .nextBuild: ".next folders in your projects"
        case .goCache: "Compiled Go packages"
        case .goModules: "Source of Go dependencies"
        case .packageCaches: "npm, pnpm, Homebrew, pip, Playwright"
        case .xcodeDerivedData: "Build products and indexes"
        case .tempFiles: "Temp files untouched for a day"
        case .nodeModules: "Installed JavaScript dependencies"
        case .pythonEnvs: "venv folders in your projects"
        case .appCaches: "Files apps keep to load faster"
        case .toolCaches: "Caches in ~/.cache"
        case .xcodeArchives: "Builds kept for App Store uploads"
        case .largeDownloads: "Files over 100 MB in Downloads"
        case .watchedFolders: "Big items in the folders you watch"
        }
    }

    /// What happens after cleaning, so the user knows the cost.
    public var consequence: String {
        switch self {
        case .goTemp: "Nothing uses these any more."
        case .nextBuild: "Recreated on your next `next build` or `next dev`."
        case .goCache: "Recreated on your next Go build, which runs slower once."
        case .goModules: "Downloaded again on your next Go build."
        case .packageCaches: "Downloaded again the next time a tool needs them."
        case .xcodeDerivedData: "Recreated on your next Xcode build."
        case .tempFiles: "Apps create new temp files when they need them."
        case .nodeModules: "Run npm, pnpm or yarn install before working in that project again."
        case .pythonEnvs: "Create it again and reinstall its packages before working in that project."
        case .appCaches: "Apps rebuild them; quit an app first for the cleanest result."
        case .toolCaches: "Tools download or rebuild them when needed."
        case .xcodeArchives: "You can no longer re-upload or symbolicate those builds."
        case .largeDownloads: "Moved to the Trash, so you can still put them back."
        case .watchedFolders: "Removed for good. Only watch folders whose contents can be recreated."
        }
    }

    public var symbol: String {
        switch self {
        case .goTemp: "wind"
        case .nextBuild: "square.stack.3d.up"
        case .goCache: "shippingbox"
        case .goModules: "arrow.down.circle"
        case .packageCaches: "archivebox"
        case .xcodeDerivedData: "hammer"
        case .tempFiles: "clock.arrow.circlepath"
        case .nodeModules: "cube"
        case .pythonEnvs: "terminal"
        case .appCaches: "app.badge"
        case .toolCaches: "wrench.and.screwdriver"
        case .xcodeArchives: "tray.full"
        case .largeDownloads: "arrow.down.doc"
        case .watchedFolders: "eye"
        }
    }
}

/// What cleaning an item actually does.
public enum CleanAction: Sendable, Hashable {
    /// Permanently remove the file or folder at the item's URL (after a safety check).
    case remove
    /// Move the item to the Trash (after a safety check). Used for the user's own files.
    case moveToTrash
    /// Run a tool that cleans its own cache, e.g. `go clean -cache`.
    case runCommand(executable: URL, arguments: [String])
}

public struct CleanableItem: Sendable, Identifiable, Hashable {
    public var id: String { url.path }
    public let category: CategoryID
    public let url: URL
    public let name: String
    public let detail: String?
    public let bytes: Int64
    public let lastUsed: Date?
    public let action: CleanAction

    public init(category: CategoryID, url: URL, name: String, detail: String? = nil,
                bytes: Int64, lastUsed: Date? = nil, action: CleanAction = .remove) {
        self.category = category
        self.url = url
        self.name = name
        self.detail = detail
        self.bytes = bytes
        self.lastUsed = lastUsed
        self.action = action
    }
}

public struct CategoryScan: Sendable {
    public let id: CategoryID
    public let items: [CleanableItem]
    public var totalBytes: Int64 { items.reduce(0) { $0 + $1.bytes } }

    public init(id: CategoryID, items: [CleanableItem]) {
        self.id = id
        self.items = items.sorted { $0.bytes > $1.bytes }
    }
}

public struct CleanResult: Sendable {
    /// Space given back to the disk right away.
    public var freedBytes: Int64 = 0
    /// Space moved to the Trash; it comes back when the Trash is emptied.
    public var trashedBytes: Int64 = 0
    public var cleanedCount: Int = 0
    public var cleanedIDs: Set<String> = []
    public var failures: [String] = []

    public init() {}

    public mutating func merge(_ other: CleanResult) {
        freedBytes += other.freedBytes
        trashedBytes += other.trashedBytes
        cleanedCount += other.cleanedCount
        cleanedIDs.formUnion(other.cleanedIDs)
        failures += other.failures
    }
}
