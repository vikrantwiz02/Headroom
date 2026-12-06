import AppKit
import HeadroomCore
import Observation
import SwiftUI

/// User settings, saved to UserDefaults as they change.
@MainActor @Observable
final class Preferences {
    private let defaults = UserDefaults.standard

    var projectRoots: [String] { didSet { defaults.set(projectRoots, forKey: "projectRoots") } }
    var watchedFolders: [String] { didSet { defaults.set(watchedFolders, forKey: "watchedFolders") } }
    var lowSpaceGB: Int { didSet { defaults.set(lowSpaceGB, forKey: "lowSpaceGB") } }
    var autoCleanGoTemp: Bool { didSet { defaults.set(autoCleanGoTemp, forKey: "autoCleanGoTemp") } }
    var autoCleanWhenLow: Bool { didSet { defaults.set(autoCleanWhenLow, forKey: "autoCleanWhenLow") } }
    var showFreeInMenuBar: Bool { didSet { defaults.set(showFreeInMenuBar, forKey: "showFreeInMenuBar") } }
    var notifyAfterAutoClean: Bool { didSet { defaults.set(notifyAfterAutoClean, forKey: "notifyAfterAutoClean") } }
    var lastAutoClean: Date? { didSet { defaults.set(lastAutoClean, forKey: "lastAutoClean") } }
    var lastLowSpaceClean: Date? { didSet { defaults.set(lastLowSpaceClean, forKey: "lastLowSpaceClean") } }
    var lastWarned: Date? { didSet { defaults.set(lastWarned, forKey: "lastWarned") } }
    var hasLaunchedBefore: Bool { didSet { defaults.set(hasLaunchedBefore, forKey: "hasLaunchedBefore") } }

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let suggested = ["Documents", "Developer", "Projects", "code", "src", "dev", "GitHub", "workspace", "repos"]
            .map { home.appendingPathComponent($0).path }
            .filter { FileManager.default.fileExists(atPath: $0) }
        projectRoots = defaults.stringArray(forKey: "projectRoots") ?? suggested
        watchedFolders = defaults.stringArray(forKey: "watchedFolders") ?? []
        lowSpaceGB = defaults.object(forKey: "lowSpaceGB") as? Int ?? 20
        autoCleanGoTemp = defaults.object(forKey: "autoCleanGoTemp") as? Bool ?? true
        autoCleanWhenLow = defaults.object(forKey: "autoCleanWhenLow") as? Bool ?? false
        showFreeInMenuBar = defaults.object(forKey: "showFreeInMenuBar") as? Bool ?? true
        notifyAfterAutoClean = defaults.object(forKey: "notifyAfterAutoClean") as? Bool ?? true
        lastAutoClean = defaults.object(forKey: "lastAutoClean") as? Date
        lastLowSpaceClean = defaults.object(forKey: "lastLowSpaceClean") as? Date
        lastWarned = defaults.object(forKey: "lastWarned") as? Date
        hasLaunchedBefore = defaults.bool(forKey: "hasLaunchedBefore")
    }

    var lowSpaceBytes: Int64 { Int64(lowSpaceGB) * 1_000_000_000 }

    /// Folders to watch without the ones Headroom refuses, such as a dangerous folder edited into the preferences by hand.
    var allowedWatchedFolders: [URL] {
        watchedFolders.map { URL(fileURLWithPath: $0) }.filter(isAllowedWatchedFolder)
    }

    func isAllowedWatchedFolder(_ url: URL) -> Bool {
        WatchedFolders.isAllowed(url, projectRoots: projectRoots.map { URL(fileURLWithPath: $0) })
    }
}

/// Pages of the main window.
enum Route: Hashable {
    case overview
    case activity
    case category(CategoryID)
}

@MainActor @Observable
final class AppModel {
    let prefs = Preferences()
    @ObservationIgnored private let history = HistoryStore(fileURL: HistoryStore.defaultURL)
    @ObservationIgnored private let sampleStore = SampleStore(fileURL: SampleStore.defaultURL)
    @ObservationIgnored private var appNames: [String: String] = [:]
    @ObservationIgnored private var maintenanceTask: Task<Void, Never>?

    var disk: DiskStatus?
    var volumeName = "Macintosh HD"
    var scans: [CategoryID: CategoryScan] = [:]
    var scanning: Set<CategoryID> = []
    var lastScan: Date?
    var busy: Set<CategoryID> = []
    var banner: Banner?
    var entries: [HistoryEntry] = []
    var samples: [DiskSample] = []
    var runningBundleIDs: Set<String> = []

    /// Items ticked in the menu bar dashboard, across all categories.
    var selection: Set<String> = []
    /// The page the main window shows.
    var route: Route? = .overview

    struct Banner: Equatable, Identifiable {
        enum Kind { case success, problem }
        let id = UUID()
        let kind: Kind
        let text: String
    }

    init() {
        entries = history.load()
        samples = sampleStore.load()
        refreshDisk()
        if Snapshot.isActive {
            Task { [weak self] in if let self { await Snapshot.run(model: self) } }
            return
        }
        if !prefs.hasLaunchedBefore {
            prefs.hasLaunchedBefore = true
            LoginItem.set(true)
            Notifier.requestPermission()
        }
        maintenanceTask = Task { [weak self] in
            await self?.scanAll()
            while !Task.isCancelled {
                await self?.runMaintenance()
                try? await Task.sleep(for: .seconds(30 * 60))
            }
        }
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.runMaintenance() }
        }
    }

    // MARK: Derived state

    var level: SpaceLevel {
        guard let disk else { return .healthy }
        return SpaceLevel(available: disk.available, lowThreshold: prefs.lowSpaceBytes)
    }

    var isScanning: Bool { !scanning.isEmpty }
    var reclaimableBytes: Int64 { scans.values.reduce(0) { $0 + $1.totalBytes } }
    var freedThisMonth: Int64 { HistoryStore.freedThisMonth(entries) }

    func items(_ id: CategoryID) -> [CleanableItem] { scans[id]?.items ?? [] }
    func total(_ id: CategoryID) -> Int64 { scans[id]?.totalBytes ?? 0 }

    var allItems: [CleanableItem] { scans.values.flatMap(\.items) }
    var selectedItems: [CleanableItem] { allItems.filter { selection.contains($0.id) } }
    var selectedBytes: Int64 { selectedItems.reduce(0) { $0 + $1.bytes } }

    /// Everything a tool rebuilds by itself: safe to clean in one go.
    var quickCleanItems: [CleanableItem] {
        CategoryID.allCases.filter { $0.tier != .review }.flatMap { items($0) }
    }
    var quickCleanBytes: Int64 { quickCleanItems.reduce(0) { $0 + $1.bytes } }

    var largestItems: [CleanableItem] { Array(allItems.sorted { $0.bytes > $1.bytes }.prefix(12)) }

    func categories(in tier: Tier) -> [CategoryID] { CategoryID.allCases.filter { $0.tier == tier } }

    /// Friendlier names for app cache folders, which are often bundle identifiers.
    func displayName(_ item: CleanableItem) -> String {
        guard item.category == .appCaches else { return item.name }
        if let cached = appNames[item.name] { return cached }
        var name = item.name
        if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: item.name) {
            name = FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: "")
        }
        appNames[item.name] = name
        return name
    }

    /// True when an app that probably owns this cache is open right now.
    func isInUse(_ item: CleanableItem) -> Bool {
        guard item.category == .appCaches else { return false }
        let key = item.name.lowercased()
        return runningBundleIDs.contains { $0 == key || $0.contains(".\(key).") || $0.hasSuffix(".\(key)") }
    }

    /// Rebuildable items in one category go straight away; anything in "Review first",
    /// or anything spanning several categories, asks first.
    func shouldConfirm(_ items: [CleanableItem]) -> Bool {
        items.contains { $0.category.tier == .review } || Set(items.map(\.category)).count > 1
    }

    // MARK: Scanning

    func refreshDisk() {
        disk = DiskStatus.current()
        let home = FileManager.default.homeDirectoryForCurrentUser
        if let name = try? home.resourceValues(forKeys: [.volumeLocalizedNameKey]).volumeLocalizedName { volumeName = name }
        if let disk, !Snapshot.isActive { samples = sampleStore.record(available: disk.available) }
    }

    func refreshIfStale() {
        refreshDisk()
        if let lastScan, Date().timeIntervalSince(lastScan) < 5 * 60 { return }
        Task { await scanAll() }
    }

    func scanAll() async {
        guard !isScanning else { return }
        refreshDisk()
        refreshRunningApps()
        await scan(groups: ScanPlan.groups)
        lastScan = Date()
    }

    private func scan(groups: [[CategoryID]]) async {
        let plan = ScanPlan(projectRoots: prefs.projectRoots.map { URL(fileURLWithPath: $0) },
                            watchedRoots: prefs.allowedWatchedFolders)
        for group in groups { scanning.formUnion(group) }
        await withTaskGroup(of: ([CategoryID], [CategoryScan]).self) { tasks in
            for group in groups {
                tasks.addTask { (group, plan.scan(group)) }
            }
            for await (group, results) in tasks {
                for scan in results { scans[scan.id] = scan }
                scanning.subtract(group)
            }
        }
        let known = Set(allItems.map(\.id))
        selection.formIntersection(known)
    }

    private func refreshRunningApps() {
        runningBundleIDs = Set(NSWorkspace.shared.runningApplications.compactMap { $0.bundleIdentifier?.lowercased() })
    }

    // MARK: Cleaning

    /// The one way anything gets cleaned: single items, a selection, a category or a quick clean.
    @discardableResult
    func delete(_ targets: [CleanableItem], automatic: Bool = false) async -> CleanResult {
        let targets = targets.filter { !busy.contains($0.category) }
        guard !targets.isEmpty else { return CleanResult() }
        let categories = Set(targets.map(\.category))
        busy.formUnion(categories)
        if !automatic { banner = nil }

        let cleaner = Cleaner(guardrail: SafetyGuard.standard(projectRoots: prefs.projectRoots.map { URL(fileURLWithPath: $0) },
                                                              watchedRoots: prefs.allowedWatchedFolders))
        let result = await Task.detached { cleaner.clean(targets) }.value

        // Drop what is gone; tools that clean themselves may leave some behind, so measure those again.
        for id in categories {
            if let scan = scans[id] {
                scans[id] = CategoryScan(id: id, items: scan.items.filter { !result.cleanedIDs.contains($0.id) })
            }
        }
        selection.subtract(result.cleanedIDs)
        busy.subtract(categories)
        let commandCategories = Set(targets.filter { if case .runCommand = $0.action { true } else { false } }.map(\.category))
        if !commandCategories.isEmpty {
            await scan(groups: Array(Set(commandCategories.map { ScanPlan.group(for: $0) })))
        }
        refreshDisk()
        record(result, targets: targets, automatic: automatic)
        return result
    }

    func clean(_ id: CategoryID) async { await delete(items(id)) }

    func quickClean() async { await delete(quickCleanItems) }

    func deleteSelection() async { await delete(selectedItems) }

    func toggle(_ item: CleanableItem) {
        if selection.contains(item.id) { selection.remove(item.id) } else { selection.insert(item.id) }
    }

    func setSelected(_ items: [CleanableItem], _ on: Bool) {
        let ids = items.map(\.id)
        if on { selection.formUnion(ids) } else { selection.subtract(ids) }
    }

    private func record(_ result: CleanResult, targets: [CleanableItem], automatic: Bool) {
        let cleaned = targets.filter { result.cleanedIDs.contains($0.id) }
        for (id, group) in Dictionary(grouping: cleaned, by: \.category) {
            let bytes = group.reduce(0) { $0 + $1.bytes }
            guard bytes > 0 else { continue }
            entries = history.append(HistoryEntry(date: Date(), category: id, freedBytes: bytes,
                                                  automatic: automatic, itemCount: group.count))
        }

        var parts: [String] = []
        if result.freedBytes > 0 {
            parts.append("Freed \(Format.bytes(result.freedBytes)) from \(Format.count(result.cleanedCount, "item")).")
        }
        if result.trashedBytes > 0 {
            parts.append("Moved \(Format.bytes(result.trashedBytes)) to the Trash. Empty the Trash to get that space back.")
        }
        if !result.failures.isEmpty {
            parts.append("Skipped \(result.failures.count): \(result.failures[0])")
        }
        if parts.isEmpty { parts.append("Nothing needed cleaning.") }
        let text = parts.joined(separator: " ")

        if automatic {
            if result.freedBytes > 0, prefs.notifyAfterAutoClean {
                Notifier.post(title: "Headroom freed \(Format.bytes(result.freedBytes))",
                              body: "Removed \(Format.count(result.cleanedCount, "item")) your tools no longer need.")
            }
            return
        }
        let banner = Banner(kind: result.failures.isEmpty ? .success : .problem, text: text)
        self.banner = banner
        if banner.kind == .success {
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                if self?.banner?.id == banner.id { self?.banner = nil }
            }
        }
    }

    // MARK: Finder

    func reveal(_ item: CleanableItem) {
        NSWorkspace.shared.activateFileViewerSelecting([item.url])
    }

    func reveal(_ items: [CleanableItem]) {
        NSWorkspace.shared.activateFileViewerSelecting(items.map(\.url))
    }

    func copyPaths(_ items: [CleanableItem]) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(items.map(\.url.path).joined(separator: "\n"), forType: .string)
    }

    // MARK: Background maintenance

    func runMaintenance() async {
        refreshDisk()
        let now = Date()
        if prefs.autoCleanGoTemp, Schedule.autoCleanDue(lastRun: prefs.lastAutoClean, now: now) {
            let goRunning = await Task.detached { Shell.isProcessRunning("go") }.value
            if !goRunning {
                await scan(groups: [[.goTemp]])
                await delete(items(.goTemp), automatic: true)
                prefs.lastAutoClean = now
            }
        }
        if prefs.autoCleanWhenLow, level != .healthy,
           Schedule.autoCleanDue(lastRun: prefs.lastLowSpaceClean, now: now, interval: 6 * 3600) {
            prefs.lastLowSpaceClean = now
            await scanAll()
            await delete(quickCleanItems, automatic: true)
        }
        if Schedule.shouldWarn(level: level, lastWarned: prefs.lastWarned, now: now), let disk {
            prefs.lastWarned = now
            Notifier.post(title: "Only \(Format.bytes(disk.available)) free on \(volumeName)",
                          body: "Open Headroom to see what you can clean.")
        }
    }

    func quit() { NSApp.terminate(nil) }
}
