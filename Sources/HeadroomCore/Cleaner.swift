import Foundation

public struct Cleaner: Sendable {
    public let guardrail: SafetyGuard
    public let tools: ToolLocator

    public init(guardrail: SafetyGuard, tools: ToolLocator = ToolLocator()) {
        self.guardrail = guardrail
        self.tools = tools
    }

    /// Cleans every item, continuing past failures.
    /// Caches are removed for good (moving them to the Trash would not free any space);
    /// the user's own files are moved to the Trash.
    public func clean(_ items: [CleanableItem]) -> CleanResult {
        var result = CleanResult()
        for item in items {
            do {
                switch item.action {
                case .remove:
                    try guardrail.validate(item.url, category: item.category)
                    try FileManager.default.removeItem(at: item.url)
                    result.freedBytes += item.bytes
                case .moveToTrash:
                    try guardrail.validate(item.url, category: item.category)
                    try FileManager.default.trashItem(at: item.url, resultingItemURL: nil)
                    result.trashedBytes += item.bytes
                case .runCommand(let executable, let arguments):
                    let out = try Shell.run(executable, arguments, path: tools.pathEnvironment)
                    guard out.status == 0 else {
                        result.failures.append("\(item.name): \(executable.lastPathComponent) exited with status \(out.status).")
                        continue
                    }
                    result.freedBytes += item.bytes
                }
                result.cleanedCount += 1
                result.cleanedIDs.insert(item.id)
            } catch let error as SafetyError {
                result.failures.append(error.description)
            } catch {
                result.failures.append("\(item.name): \(error.localizedDescription)")
            }
        }
        return result
    }
}

/// Runs the right scanner for each category.
public struct ScanPlan: Sendable {
    public let projectRoots: [URL]
    public let locations: Locations
    public let tools: ToolLocator

    public init(projectRoots: [URL], locations: Locations = Locations(), tools: ToolLocator = ToolLocator()) {
        self.projectRoots = projectRoots
        self.locations = locations
        self.tools = tools
    }

    /// Groups of categories that are scanned together. Project folders are walked once for two categories.
    public static let groups: [[CategoryID]] = [
        [.goTemp], [.goCache], [.goModules], [.packageCaches], [.xcodeDerivedData], [.xcodeArchives],
        [.appCaches], [.toolCaches], [.largeDownloads], [.nextBuild, .nodeModules],
    ]

    public func scan(_ group: [CategoryID]) -> [CategoryScan] {
        switch group.first! {
        case .goTemp: [GoTempScanner(tempDirectory: locations.temp).scan()]
        case .goCache: [GoCacheScanner(tools: tools).scan()]
        case .goModules: [GoModulesScanner(tools: tools).scan()]
        case .packageCaches: [PackageCacheScanner(tools: tools).scan()]
        case .xcodeDerivedData: [ChildFolderScanner(category: .xcodeDerivedData, parent: locations.derivedData, minimumBytes: 1_000_000).scan()]
        case .xcodeArchives: [ChildFolderScanner(category: .xcodeArchives, parent: locations.archives, minimumBytes: 1_000_000).scan()]
        case .appCaches: [ChildFolderScanner(category: .appCaches, parent: locations.caches).scan()]
        case .toolCaches: [ChildFolderScanner(category: .toolCaches, parent: locations.toolCaches).scan()]
        case .largeDownloads: [LargeFileScanner(folder: locations.downloads).scan()]
        case .nextBuild, .nodeModules:
            { let r = ProjectScanner(roots: projectRoots).scan(); return [r.next, r.nodeModules] }()
        }
    }

    public static func group(for id: CategoryID) -> [CategoryID] {
        groups.first { $0.contains(id) } ?? [id]
    }
}
