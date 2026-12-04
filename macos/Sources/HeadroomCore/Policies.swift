import Foundation

public struct DiskStatus: Sendable, Equatable {
    public let total: Int64
    public let available: Int64
    public var used: Int64 { max(0, total - available) }
    public var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }

    public init(total: Int64, available: Int64) {
        self.total = total
        self.available = available
    }

    /// Space on the volume that holds the home folder, as Finder reports it.
    public static func current(for url: URL = FileManager.default.homeDirectoryForCurrentUser) -> DiskStatus? {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity else { return nil }
        let available = v.volumeAvailableCapacityForImportantUsage ?? Int64(v.volumeAvailableCapacity ?? 0)
        return DiskStatus(total: Int64(total), available: available)
    }
}

public enum SpaceLevel: Sendable, Equatable {
    case healthy, low, critical

    public init(available: Int64, lowThreshold: Int64) {
        if available < lowThreshold / 2 { self = .critical }
        else if available < lowThreshold { self = .low }
        else { self = .healthy }
    }
}

public enum Schedule {
    /// The automatic clean runs at most once per `interval`.
    public static func autoCleanDue(lastRun: Date?, now: Date, interval: TimeInterval = 20 * 3600) -> Bool {
        guard let lastRun else { return true }
        return now.timeIntervalSince(lastRun) >= interval
    }

    /// Warn about low space at most once per `interval`, and only while it is low.
    public static func shouldWarn(level: SpaceLevel, lastWarned: Date?, now: Date, interval: TimeInterval = 12 * 3600) -> Bool {
        guard level != .healthy else { return false }
        guard let lastWarned else { return true }
        return now.timeIntervalSince(lastWarned) >= interval
    }
}

public struct HistoryEntry: Codable, Sendable, Identifiable, Equatable {
    public var id: UUID = UUID()
    public let date: Date
    public let category: CategoryID
    public let freedBytes: Int64
    public let automatic: Bool
    /// How many items were cleaned. Missing in entries written by version 1.0.
    public var itemCount: Int?

    public init(date: Date, category: CategoryID, freedBytes: Int64, automatic: Bool, itemCount: Int? = nil) {
        self.date = date
        self.category = category
        self.freedBytes = freedBytes
        self.automatic = automatic
        self.itemCount = itemCount
    }
}

/// Cleaning history, kept as a small JSON file.
public struct HistoryStore: Sendable {
    public let fileURL: URL
    public let limit: Int

    public init(fileURL: URL, limit: Int = 300) {
        self.fileURL = fileURL
        self.limit = limit
    }

    public static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Headroom/history.json")
    }

    public func load() -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
    }

    @discardableResult
    public func append(_ entry: HistoryEntry) -> [HistoryEntry] {
        var all = load()
        all.insert(entry, at: 0)
        if all.count > limit { all.removeLast(all.count - limit) }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(all) { try? data.write(to: fileURL, options: .atomic) }
        return all
    }

    public static func freedThisMonth(_ entries: [HistoryEntry], now: Date = Date(), calendar: Calendar = .current) -> Int64 {
        entries.filter { calendar.isDate($0.date, equalTo: now, toGranularity: .month) }.reduce(0) { $0 + $1.freedBytes }
    }
}

/// Free space at one moment, for the trend chart.
public struct DiskSample: Codable, Sendable, Equatable {
    public let date: Date
    public let available: Int64

    public init(date: Date, available: Int64) {
        self.date = date
        self.available = available
    }
}

/// Keeps roughly one free-space sample per half hour for the last 30 days.
public struct SampleStore: Sendable {
    public let fileURL: URL
    public let maxAge: TimeInterval
    public let minimumSpacing: TimeInterval

    public init(fileURL: URL, maxAge: TimeInterval = 30 * 24 * 3600, minimumSpacing: TimeInterval = 25 * 60) {
        self.fileURL = fileURL
        self.maxAge = maxAge
        self.minimumSpacing = minimumSpacing
    }

    public static var defaultURL: URL {
        HistoryStore.defaultURL.deletingLastPathComponent().appendingPathComponent("samples.json")
    }

    public func load() -> [DiskSample] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([DiskSample].self, from: data)) ?? []
    }

    /// Adds a sample unless the last one is very recent; always drops samples older than `maxAge`.
    @discardableResult
    public func record(available: Int64, now: Date = Date()) -> [DiskSample] {
        var all = load().filter { now.timeIntervalSince($0.date) <= maxAge }
        if let last = all.last, now.timeIntervalSince(last.date) < minimumSpacing { return all }
        all.append(DiskSample(date: now, available: available))
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        if let data = try? encoder.encode(all) { try? data.write(to: fileURL, options: .atomic) }
        return all
    }
}
