import XCTest
@testable import HeadroomCore

final class HeadroomCoreTests: XCTestCase {
    var sandbox: URL!
    let fm = FileManager.default

    override func setUpWithError() throws {
        sandbox = fm.temporaryDirectory.appendingPathComponent("headroom-tests-\(UUID().uuidString)")
        try fm.createDirectory(at: sandbox, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? fm.removeItem(at: sandbox)
    }

    @discardableResult
    func makeDir(_ relative: String, bytes: Int = 0, age: TimeInterval = 0) throws -> URL {
        let url = sandbox.appendingPathComponent(relative)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        if bytes > 0 { try Data(repeating: 7, count: bytes).write(to: url.appendingPathComponent("blob.bin")) }
        if age > 0 { try setAge(url, age) }
        return url
    }

    func setAge(_ url: URL, _ age: TimeInterval) throws {
        try fm.setAttributes([.modificationDate: Date().addingTimeInterval(-age)], ofItemAtPath: url.path)
    }

    // MARK: SafetyGuard

    func testGuardAcceptsMatchingFolderInsideRoot() throws {
        let url = try makeDir("proj/node_modules")
        XCTAssertNoThrow(try SafetyGuard(allowedRoots: [sandbox]).validate(url, category: .nodeModules))
    }

    func testGuardRejectsWrongName() throws {
        let url = try makeDir("proj/src")
        XCTAssertThrowsError(try SafetyGuard(allowedRoots: [sandbox]).validate(url, category: .nodeModules)) {
            XCTAssertEqual($0 as? SafetyError, .unexpectedName(url.path))
        }
    }

    func testGuardRejectsOutsideRoot() throws {
        let other = fm.temporaryDirectory.appendingPathComponent("headroom-outside-\(UUID().uuidString)/node_modules")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: other.deletingLastPathComponent()) }
        XCTAssertThrowsError(try SafetyGuard(allowedRoots: [sandbox]).validate(other, category: .nodeModules))
    }

    func testGuardRejectsSymlinkEvenWithMatchingName() throws {
        let target = try makeDir("real/stuff")
        let link = sandbox.appendingPathComponent("proj/node_modules")
        try fm.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: target)
        XCTAssertThrowsError(try SafetyGuard(allowedRoots: [sandbox]).validate(link, category: .nodeModules)) {
            XCTAssertEqual($0 as? SafetyError, .symlink(link.path))
        }
    }

    func testGuardRejectsSiblingRootWithSharedPrefix() throws {
        // /tmp/x/proj must not be treated as inside /tmp/x/pro
        let root = try makeDir("pro")
        let url = try makeDir("proj/node_modules")
        XCTAssertThrowsError(try SafetyGuard(allowedRoots: [root]).validate(url, category: .nodeModules))
    }

    func testGoTempNamePatterns() {
        XCTAssertTrue(SafetyGuard.nameMatches("go-build3142260404", category: .goTemp))
        XCTAssertTrue(SafetyGuard.nameMatches("go-link-3990886066", category: .goTemp))
        XCTAssertFalse(SafetyGuard.nameMatches("golang-stuff", category: .goTemp))
        XCTAssertFalse(SafetyGuard.nameMatches("tmp.jAF2BvSIz6", category: .goTemp))
    }

    // MARK: Sizes

    func testDirectorySizeCountsFiles() throws {
        let url = try makeDir("sized", bytes: 64 * 1024)
        XCTAssertGreaterThanOrEqual(DirectorySize.allocatedBytes(of: url), 64 * 1024)
    }

    func testDirectorySizeCountsHardLinkOnce() throws {
        let url = try makeDir("linked", bytes: 128 * 1024)
        try fm.linkItem(at: url.appendingPathComponent("blob.bin"), to: url.appendingPathComponent("blob2.bin"))
        let size = DirectorySize.allocatedBytes(of: url)
        XCTAssertLessThan(size, 2 * 128 * 1024)
    }

    // MARK: Scanners

    func testGoTempScannerOnlyFindsOldGoFolders() throws {
        try makeDir("go-build111", bytes: 4096, age: 3 * 24 * 3600)
        try makeDir("go-link-222", bytes: 4096, age: 2 * 24 * 3600)
        try makeDir("go-build333", bytes: 4096)               // too recent: may belong to a running build
        try makeDir("tmp.unrelated", bytes: 4096, age: 9 * 24 * 3600)
        let names = GoTempScanner(tempDirectory: sandbox).scan().items.map(\.name).sorted()
        XCTAssertEqual(names, ["go-build111", "go-link-222"])
    }

    func testProjectScannerFindsTopLevelFoldersAndSkipsRecentNext() throws {
        try makeDir("a/node_modules/dep/node_modules", bytes: 1024)
        try makeDir("a/.next", bytes: 1024, age: 5 * 3600)
        try makeDir("b/.next", bytes: 1024) // dev server likely running
        try makeDir("c/.git/node_modules", bytes: 1024) // inside .git, skipped
        let result = ProjectScanner(roots: [sandbox]).scan()
        XCTAssertEqual(result.nodeModules.items.map(\.name), ["a"])
        XCTAssertEqual(result.next.items.map(\.name), ["a"])
    }

    // MARK: Cleaner

    func testCleanerRemovesValidatedFoldersAndReportsSkips() throws {
        let good = try makeDir("go-build999", bytes: 4096, age: 3 * 24 * 3600)
        let bad = try makeDir("important", bytes: 4096)
        let items = [
            CleanableItem(category: .goTemp, url: good, name: "good", bytes: 4096),
            CleanableItem(category: .goTemp, url: bad, name: "bad", bytes: 4096),
        ]
        let result = Cleaner(guardrail: SafetyGuard(allowedRoots: [sandbox])).clean(items)
        XCTAssertFalse(fm.fileExists(atPath: good.path))
        XCTAssertTrue(fm.fileExists(atPath: bad.path))
        XCTAssertEqual(result.cleanedCount, 1)
        XCTAssertEqual(result.freedBytes, 4096)
        XCTAssertEqual(result.failures.count, 1)
    }

    // MARK: Policies

    func testScheduleRunsOncePerInterval() {
        let now = Date()
        XCTAssertTrue(Schedule.autoCleanDue(lastRun: nil, now: now))
        XCTAssertFalse(Schedule.autoCleanDue(lastRun: now.addingTimeInterval(-3600), now: now))
        XCTAssertTrue(Schedule.autoCleanDue(lastRun: now.addingTimeInterval(-21 * 3600), now: now))
    }

    func testSpaceLevelsAndWarnings() {
        let gb: Int64 = 1 << 30
        XCTAssertEqual(SpaceLevel(available: 40 * gb, lowThreshold: 15 * gb), .healthy)
        XCTAssertEqual(SpaceLevel(available: 10 * gb, lowThreshold: 15 * gb), .low)
        XCTAssertEqual(SpaceLevel(available: 5 * gb, lowThreshold: 15 * gb), .critical)
        let now = Date()
        XCTAssertFalse(Schedule.shouldWarn(level: .healthy, lastWarned: nil, now: now))
        XCTAssertTrue(Schedule.shouldWarn(level: .low, lastWarned: nil, now: now))
        XCTAssertFalse(Schedule.shouldWarn(level: .low, lastWarned: now.addingTimeInterval(-600), now: now))
    }

    func testHistoryPersistsAndSumsCurrentMonth() {
        let store = HistoryStore(fileURL: sandbox.appendingPathComponent("h/history.json"), limit: 3)
        let now = Date()
        store.append(HistoryEntry(date: now.addingTimeInterval(-90 * 24 * 3600), category: .goTemp, freedBytes: 999, automatic: true))
        store.append(HistoryEntry(date: now, category: .nextBuild, freedBytes: 100, automatic: false))
        store.append(HistoryEntry(date: now, category: .goTemp, freedBytes: 50, automatic: true))
        let all = store.append(HistoryEntry(date: now, category: .goCache, freedBytes: 25, automatic: false))
        XCTAssertEqual(all.count, 3) // limit enforced, oldest dropped
        XCTAssertEqual(store.load().count, 3)
        XCTAssertEqual(HistoryStore.freedThisMonth(all, now: now), 175)
    }

    // MARK: Version 1.1: scopes, new scanners, trash, samples

    func testDirectChildScopeRejectsDeeperItems() throws {
        let caches = try makeDir("Caches")
        let direct = try makeDir("Caches/com.example.app", bytes: 1024)
        let deeper = try makeDir("Caches/com.example.app/inner", bytes: 1024)
        let guardrail = SafetyGuard(scopes: [.appCaches: Scope(roots: [caches], directChildOnly: true)])
        XCTAssertNoThrow(try guardrail.validate(direct, category: .appCaches))
        XCTAssertThrowsError(try guardrail.validate(deeper, category: .appCaches))
        XCTAssertThrowsError(try guardrail.validate(caches, category: .appCaches))
    }

    func testCategoryScopesDoNotLeakIntoEachOther() throws {
        let projects = try makeDir("projects")
        let downloads = try makeDir("Downloads")
        let file = downloads.appendingPathComponent("big.dmg")
        try Data(repeating: 1, count: 2048).write(to: file)
        let guardrail = SafetyGuard(scopes: [.nodeModules: Scope(roots: [projects]),
                                             .largeDownloads: Scope(roots: [downloads], filesOnly: true)])
        XCTAssertNoThrow(try guardrail.validate(file, category: .largeDownloads))
        XCTAssertThrowsError(try guardrail.validate(file, category: .nodeModules)) // wrong category for that place
        let folder = try makeDir("Downloads/some-folder")
        XCTAssertThrowsError(try guardrail.validate(folder, category: .largeDownloads)) {
            XCTAssertEqual($0 as? SafetyError, .notAFile(folder.path))
        }
    }

    func testAppCacheNamesSkipAppleAndOtherCategories() {
        XCTAssertTrue(SafetyGuard.nameMatches("com.google.Chrome", category: .appCaches))
        XCTAssertFalse(SafetyGuard.nameMatches("com.apple.Safari", category: .appCaches))
        XCTAssertFalse(SafetyGuard.nameMatches("go-build", category: .appCaches))
        XCTAssertFalse(SafetyGuard.nameMatches("Homebrew", category: .appCaches))
    }

    func testChildFolderScannerListsBigChildrenAndNamesDerivedData() throws {
        let parent = try makeDir("DerivedData")
        try makeDir("DerivedData/MyApp-abcdefghijklmnopqrstuvwxyz", bytes: 64 * 1024)
        try makeDir("DerivedData/tiny", bytes: 10)
        let scan = ChildFolderScanner(category: .xcodeDerivedData, parent: parent, minimumBytes: 32 * 1024).scan()
        XCTAssertEqual(scan.items.map(\.name), ["MyApp"])
    }

    func testLargeFileScannerFindsOnlyBigFilesAndTrashesThem() throws {
        let downloads = try makeDir("Downloads")
        try Data(repeating: 1, count: 300 * 1024).write(to: downloads.appendingPathComponent("installer.dmg"))
        try Data(repeating: 1, count: 1024).write(to: downloads.appendingPathComponent("notes.txt"))
        let scan = LargeFileScanner(folder: downloads, minimumBytes: 200 * 1024).scan()
        XCTAssertEqual(scan.items.map(\.name), ["installer.dmg"])
        XCTAssertEqual(scan.items.first?.action, .moveToTrash)

        let result = Cleaner(guardrail: SafetyGuard(scopes: [.largeDownloads: Scope(roots: [downloads], filesOnly: true)]))
            .clean(scan.items)
        XCTAssertEqual(result.cleanedCount, 1)
        XCTAssertEqual(result.freedBytes, 0)
        XCTAssertGreaterThan(result.trashedBytes, 0)
        XCTAssertFalse(fm.fileExists(atPath: downloads.appendingPathComponent("installer.dmg").path))
    }

    func testEveryCategoryHasAScanGroupAndStandardScope() {
        let grouped = Set(ScanPlan.groups.flatMap { $0 })
        XCTAssertEqual(grouped, Set(CategoryID.allCases))
        let guardrail = SafetyGuard.standard(projectRoots: [sandbox])
        XCTAssertEqual(Set(guardrail.scopes.keys), Set(CategoryID.allCases))
    }

    func testSampleStoreSpacesAndExpiresSamples() {
        let store = SampleStore(fileURL: sandbox.appendingPathComponent("s/samples.json"), maxAge: 3600, minimumSpacing: 600)
        let now = Date()
        store.record(available: 1, now: now.addingTimeInterval(-7200)) // will expire
        store.record(available: 2, now: now.addingTimeInterval(-1200))
        store.record(available: 3, now: now.addingTimeInterval(-1000))  // too close to previous, ignored
        let all = store.record(available: 4, now: now)
        XCTAssertEqual(all.map(\.available), [2, 4])
    }

    func testCleanResultMerge() {
        var a = CleanResult(); a.freedBytes = 5; a.cleanedIDs = ["x"]
        var b = CleanResult(); b.trashedBytes = 7; b.failures = ["oops"]; b.cleanedIDs = ["y"]
        a.merge(b)
        XCTAssertEqual(a.freedBytes, 5)
        XCTAssertEqual(a.trashedBytes, 7)
        XCTAssertEqual(a.cleanedIDs, ["x", "y"])
        XCTAssertEqual(a.failures, ["oops"])
    }

    // MARK: Shared spec

    /// The same cases run in the Windows test suite, so both apps follow one set of rules.
    func testSharedSafetyCasesFromSpec() throws {
        struct Spec: Decodable {
            struct Case: Decodable { let category: String; let name: String; let allowed: Bool; let platforms: [String] }
            let cases: [Case]
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("spec/safety-cases.json"))
        let cases = try JSONDecoder().decode(Spec.self, from: data).cases.filter { $0.platforms.contains("macos") }
        XCTAssertGreaterThan(cases.count, 15)
        for c in cases {
            let category = try XCTUnwrap(CategoryID(rawValue: c.category), "Unknown category \(c.category) in spec")
            XCTAssertEqual(SafetyGuard.nameMatches(c.name, category: category), c.allowed, "\(c.category) / \(c.name)")
        }
    }
}
