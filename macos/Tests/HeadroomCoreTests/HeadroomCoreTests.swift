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

    // MARK: Version 1.3: old temp files, Python environments, folders to watch

    /// A folder (or file, with `file: true`) whose own and children's modification dates are `age` seconds ago.
    @discardableResult
    func makeOld(_ relative: String, bytes: Int, age: TimeInterval, file: Bool = false) throws -> URL {
        let url = sandbox.appendingPathComponent(relative)
        if file {
            try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 7, count: bytes).write(to: url)
        } else {
            try makeDir(relative, bytes: bytes)
            if bytes > 0 { try setAge(url.appendingPathComponent("blob.bin"), age) }
        }
        try setAge(url, age)
        return url
    }

    func makeFile(_ relative: String, bytes: Int = 16) throws -> URL {
        let url = sandbox.appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
        return url
    }

    let day: TimeInterval = 24 * 3600
    let big = 2_000_000

    func testTempFilesScannerUsesTheOneDayAgeBoundary() throws {
        let temp = try makeDir("T")
        try makeOld("T/tmp.old", bytes: big, age: day + 60)
        try makeOld("T/tmp.almost", bytes: big, age: day - 60)
        try makeOld("T/old.log", bytes: big, age: day + 60, file: true)
        // The folder itself is old, but something directly inside it changed recently.
        let busy = try makeOld("T/tmp.busy", bytes: big, age: 3 * day)
        try Data(repeating: 1, count: 10).write(to: busy.appendingPathComponent("fresh.txt"))
        try setAge(busy, 3 * day)
        let scan = TempFilesScanner(directories: [temp]).scan()
        XCTAssertEqual(scan.items.map(\.name).sorted(), ["old.log", "tmp.old"])
        XCTAssertTrue(scan.items.allSatisfy { $0.category == .tempFiles && $0.action == .remove })
    }

    func testTempFilesScannerSkipsSmallItems() throws {
        let temp = try makeDir("T")
        try makeOld("T/tmp.big", bytes: big, age: 2 * day)
        try makeOld("T/tmp.small", bytes: 500_000, age: 2 * day)
        try makeOld("T/small.log", bytes: 500_000, age: 2 * day, file: true)
        XCTAssertEqual(TempFilesScanner(directories: [temp]).scan().items.map(\.name), ["tmp.big"])
    }

    func testTempFilesScannerSkipsItemsOwnedBySomeoneElse() throws {
        let temp = try makeDir("T")
        try makeOld("T/tmp.mine", bytes: big, age: 2 * day)
        XCTAssertEqual(TempFilesScanner(directories: [temp]).scan().items.count, 1)
        XCTAssertTrue(TempFilesScanner(directories: [temp], ownerID: getuid() + 1).scan().items.isEmpty)
    }

    func testTempFilesScannerFollowsTheNameRule() throws {
        let temp = try makeDir("T")
        for name in ["tmp.yYN0WzyzD2", "go-build123", "go-link-456", ".hidden", "com.apple.Safari", "TemporaryItems",
                     "app.headroom.Headroom"] {
            try makeOld("T/\(name)", bytes: big, age: 2 * day)
        }
        XCTAssertEqual(TempFilesScanner(directories: [temp]).scan().items.map(\.name), ["tmp.yYN0WzyzD2"])
    }

    func testTempFilesScannerSkipsLinks() throws {
        let temp = try makeDir("T")
        let target = try makeOld("elsewhere", bytes: big, age: 2 * day)
        try fm.createSymbolicLink(at: temp.appendingPathComponent("tmp.link"), withDestinationURL: target)
        XCTAssertTrue(TempFilesScanner(directories: [temp]).scan().items.isEmpty)
    }

    func testTempFilesScannerLooksInBothRoots() throws {
        let userTemp = try makeDir("var-T")
        let sharedTemp = try makeDir("private-tmp")
        try makeOld("var-T/tmp.one", bytes: big, age: 2 * day)
        try makeOld("private-tmp/repo-copy", bytes: big, age: 2 * day)
        let scan = TempFilesScanner(directories: [userTemp, sharedTemp]).scan()
        XCTAssertEqual(scan.items.map(\.name).sorted(), ["repo-copy", "tmp.one"])
        XCTAssertEqual(Set(scan.items.compactMap(\.detail)),
                       [userTemp.appendingPathComponent("tmp.one").path, sharedTemp.appendingPathComponent("repo-copy").path])
    }

    func testTempFilesAreRebuiltAutomaticallySoQuickCleanIncludesThem() {
        XCTAssertEqual(CategoryID.tempFiles.tier, .oneClick)
        XCTAssertEqual(CategoryID.tempFiles.title, "Old temp files")
        XCTAssertEqual(CategoryID.tempFiles.summary, "Temp files untouched for a day")
        XCTAssertEqual(CategoryID.pythonEnvs.tier, .review)
        XCTAssertEqual(CategoryID.pythonEnvs.consequence, "Create it again and reinstall its packages before working in that project.")
        XCTAssertEqual(CategoryID.watchedFolders.tier, .review)
        XCTAssertEqual(CategoryID.watchedFolders.consequence, "Removed for good. Only watch folders whose contents can be recreated.")
    }

    func testStandardGuardScopesTempFilesToBothRootsAndChecksAgeAndName() throws {
        let userTemp = try makeDir("var-T")
        let sharedTemp = try makeDir("private-tmp")
        let locations = Locations(home: try makeDir("home"), temp: userTemp, sharedTemp: sharedTemp)
        let guardrail = SafetyGuard.standard(projectRoots: [], locations: locations)
        XCTAssertNoThrow(try guardrail.validate(try makeOld("var-T/tmp.a", bytes: 10, age: 2 * day), category: .tempFiles))
        XCTAssertNoThrow(try guardrail.validate(try makeOld("private-tmp/tmp.b", bytes: 10, age: 2 * day), category: .tempFiles))
        let fresh = try makeDir("private-tmp/tmp.fresh", bytes: 10)
        XCTAssertThrowsError(try guardrail.validate(fresh, category: .tempFiles)) {
            XCTAssertEqual($0 as? SafetyError, .recentlyUsed(fresh.path))
        }
        let deeper = try makeOld("private-tmp/tmp.b/inner", bytes: 10, age: 2 * day)
        XCTAssertThrowsError(try guardrail.validate(deeper, category: .tempFiles)) {
            XCTAssertEqual($0 as? SafetyError, .outsideAllowedRoots(deeper.path))
        }
        let go = try makeOld("var-T/go-build1", bytes: 10, age: 2 * day)
        XCTAssertThrowsError(try guardrail.validate(go, category: .tempFiles)) {
            XCTAssertEqual($0 as? SafetyError, .unexpectedName(go.path))
        }
        XCTAssertThrowsError(try guardrail.validate(sharedTemp, category: .tempFiles))
    }

    /// A real-looking venv: pyvenv.cfg with a home key, bin/python3 and lib/python3.12/site-packages.
    @discardableResult
    func makeVenv(_ relative: String, cfg: String = "home = /usr/local/bin\ninclude-system-site-packages = false\n",
                  python: Bool = true, sitePackages: Bool = true) throws -> URL {
        let env = try makeDir(relative)
        try cfg.write(to: env.appendingPathComponent("pyvenv.cfg"), atomically: false, encoding: .utf8)
        if python { _ = try makeFile("\(relative)/bin/python3") }
        if sitePackages { try makeDir("\(relative)/lib/python3.12/site-packages") }
        return env
    }

    func testProjectScannerFindsPythonEnvironmentsWhateverTheirName() throws {
        try makeVenv("api/venv")
        try makeDir("api/venv/lib/python3.12/site-packages/node_modules", bytes: 1024)
        try makeVenv("web/.venv")
        try makeVenv("tool/env-3.11")
        let result = ProjectScanner(roots: [sandbox]).scan()
        XCTAssertEqual(result.pythonEnvs.items.map(\.name).sorted(), [".venv in web", "env-3.11 in tool", "venv in api"])
        let api = try XCTUnwrap(result.pythonEnvs.items.first { $0.name == "venv in api" })
        XCTAssertEqual(api.detail.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path },
                       sandbox.appendingPathComponent("api/venv").resolvingSymlinksInPath().path)
        XCTAssertEqual(api.category, .pythonEnvs)
        XCTAssertTrue(result.nodeModules.items.isEmpty, "the contents of an environment are not searched")
    }

    func testProjectScannerSkipsVenvWithoutMarkerAndDoesNotDescend() throws {
        try makeDir("old/venv/node_modules", bytes: 1024)
        try makeVenv("old/venv/nested")
        try makeDir("other/.venv/inner/node_modules", bytes: 1024)
        let result = ProjectScanner(roots: [sandbox]).scan()
        XCTAssertTrue(result.pythonEnvs.items.isEmpty)
        XCTAssertTrue(result.nodeModules.items.isEmpty)
    }

    func testProjectScannerDoesNotLookInsideOtherSkippedFolders() throws {
        try makeVenv("app/.git/venv")
        try makeVenv("app/target/venv")
        XCTAssertTrue(ProjectScanner(roots: [sandbox]).scan().pythonEnvs.items.isEmpty)
    }

    func testProjectScannerRejectsLookalikes() throws {
        // A repository with a stray pyvenv.cfg and the full layout is a project, not an environment.
        try makeVenv("repo")
        try makeDir("repo/.git")
        try makeVenv("withproject/env")
        _ = try makeFile("withproject/env/pyproject.toml")
        try makeVenv("nohome/venv", cfg: "version = 3.12.1\n")
        try makeVenv("nopython/venv", python: false)
        try makeVenv("nosite/venv", sitePackages: false)
        let result = ProjectScanner(roots: [sandbox]).scan()
        XCTAssertTrue(result.pythonEnvs.items.isEmpty, "\(result.pythonEnvs.items.map(\.name))")
    }

    func testProjectScannerIgnoresLinkedMarker() throws {
        let env = try makeVenv("proj/venv")
        try fm.removeItem(at: env.appendingPathComponent("pyvenv.cfg"))
        let real = try makeFile("real.cfg")
        try "home = /usr/bin\n".write(to: real, atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(at: env.appendingPathComponent("pyvenv.cfg"), withDestinationURL: real)
        XCTAssertTrue(ProjectScanner(roots: [sandbox]).scan().pythonEnvs.items.isEmpty)
    }

    func testPythonEnvironmentLastUsedIncludesProjectFiles() throws {
        let env = try makeVenv("proj/.venv")
        try setAge(env.appendingPathComponent("pyvenv.cfg"), 30 * day)
        try setAge(env, 30 * day)
        try setAge(try makeFile("proj/pyproject.toml"), 20 * day)
        try setAge(try makeFile("proj/requirements-dev.txt"), 2 * day)
        try setAge(try makeFile("proj/notes.txt"), 0) // not a Python project file
        let item = try XCTUnwrap(ProjectScanner(roots: [sandbox]).scan().pythonEnvs.items.first)
        let lastUsed = try XCTUnwrap(item.lastUsed)
        XCTAssertEqual(lastUsed.timeIntervalSinceNow, -2 * day, accuracy: 5)
    }

    func testGuardAcceptsOnlyRealPythonEnvironments() throws {
        let guardrail = SafetyGuard(allowedRoots: [sandbox])
        XCTAssertNoThrow(try guardrail.validate(try makeVenv("good/.venv"), category: .pythonEnvs))

        var bad: [URL] = []
        bad.append(try makeDir("bare/venv", bytes: 1024))
        bad.append(try makeVenv("nohome/venv", cfg: "version = 3.12.1\n"))
        bad.append(try makeVenv("nopython/venv", python: false))
        bad.append(try makeVenv("nosite/venv", sitePackages: false))
        let repo = try makeVenv("repo"); try makeDir("repo/.git"); bad.append(repo)
        let project = try makeVenv("proj/env"); _ = try makeFile("proj/env/setup.py"); bad.append(project)
        let folderMarker = try makeVenv("dir/venv")
        try fm.removeItem(at: folderMarker.appendingPathComponent("pyvenv.cfg"))
        try makeDir("dir/venv/pyvenv.cfg"); bad.append(folderMarker)
        let linkedMarker = try makeVenv("link/venv")
        try fm.removeItem(at: linkedMarker.appendingPathComponent("pyvenv.cfg"))
        let real = try makeFile("real.cfg")
        try "home = /usr/bin\n".write(to: real, atomically: false, encoding: .utf8)
        try fm.createSymbolicLink(at: linkedMarker.appendingPathComponent("pyvenv.cfg"), withDestinationURL: real)
        bad.append(linkedMarker)

        for url in bad {
            XCTAssertThrowsError(try guardrail.validate(url, category: .pythonEnvs), url.path) {
                XCTAssertEqual($0 as? SafetyError, .unexpectedName(url.path))
            }
        }
    }

    func testPyvenvHomeKeyAllowsSpacesAroundEquals() throws {
        XCTAssertTrue(SafetyGuard.isPythonEnvironment(try makeVenv("a/venv", cfg: "home=/usr/bin\n")))
        XCTAssertTrue(SafetyGuard.isPythonEnvironment(try makeVenv("b/venv", cfg: "version = 3\n  home   =   /opt/py/bin\n")))
        XCTAssertFalse(SafetyGuard.isPythonEnvironment(try makeVenv("c/venv", cfg: "homepage = x\n# home = y\n")))
    }

    func testStandardGuardScopesPythonEnvironmentsToProjectFolders() throws {
        let projects = try makeDir("projects")
        let inside = try makeVenv("projects/app/.venv")
        let outside = try makeVenv("elsewhere/.venv")
        let guardrail = SafetyGuard.standard(projectRoots: [projects], locations: Locations(home: try makeDir("home")))
        XCTAssertNoThrow(try guardrail.validate(inside, category: .pythonEnvs))
        XCTAssertThrowsError(try guardrail.validate(outside, category: .pythonEnvs))
    }

    func testStandardGuardScopesWatchedFoldersToDirectChildren() throws {
        let watched = try makeDir("watched")
        let child = try makeDir("watched/.hidden-cache", bytes: 1024)
        let file = try makeFile("watched/3f9a2b", bytes: 1024)
        let deeper = try makeDir("watched/.hidden-cache/inner", bytes: 1024)
        let link = watched.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: try makeDir("target"))
        let locations = Locations(home: try makeDir("home"))
        let guardrail = SafetyGuard.standard(projectRoots: [], watchedRoots: [watched], locations: locations)
        XCTAssertNoThrow(try guardrail.validate(child, category: .watchedFolders))
        XCTAssertNoThrow(try guardrail.validate(file, category: .watchedFolders))
        XCTAssertThrowsError(try guardrail.validate(deeper, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .outsideAllowedRoots(deeper.path))
        }
        XCTAssertThrowsError(try guardrail.validate(watched, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .isRoot(watched.path))
        }
        XCTAssertThrowsError(try guardrail.validate(link, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .symlink(link.path))
        }
        // Without watched folders nothing is in scope.
        XCTAssertThrowsError(try SafetyGuard.standard(projectRoots: [], locations: locations).validate(child, category: .watchedFolders))
    }

    func testStandardGuardIgnoresRefusedWatchedFolders() throws {
        let home = try makeDir("home")
        let child = try makeDir("home/stuff", bytes: 1024)
        let guardrail = SafetyGuard.standard(projectRoots: [], watchedRoots: [home], locations: Locations(home: home))
        XCTAssertThrowsError(try guardrail.validate(child, category: .watchedFolders))
    }

    func testWatchedFoldersRefuseDangerousFolders() throws {
        let home = try makeDir("home")
        for path in ["/", "/System", "/Library", "/Applications", "/Users", "/usr", "/bin", "/private"] {
            XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: path), home: home), path)
        }
        for name in ["Documents", "Desktop", "Downloads", "Library"] {
            let url = try makeDir("home/\(name)")
            XCTAssertFalse(WatchedFolders.isAllowed(url, home: home), name)
        }
        XCTAssertFalse(WatchedFolders.isAllowed(home, home: home), "the home folder")
        XCTAssertFalse(WatchedFolders.isAllowed(sandbox, home: home), "a folder that contains the home folder")
        XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: NSHomeDirectory())), "the real home folder")

        let link = sandbox.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: try makeDir("target"))
        XCTAssertFalse(WatchedFolders.isAllowed(link, home: home), "a link is never followed")

        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("home/.surrogent/check-cache"), home: home))
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("build-cache"), home: home))
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("home/Documents/scratch"), home: home), "inside Documents is fine")
    }

    func testChildFolderScannerCanIncludeFiles() throws {
        let parent = try makeDir("watched")
        try makeDir("watched/big-folder", bytes: 64 * 1024)
        _ = try makeFile("watched/big.bin", bytes: 64 * 1024)
        _ = try makeFile("watched/small.bin", bytes: 1024)
        let folders = ChildFolderScanner(category: .watchedFolders, parent: parent, minimumBytes: 32 * 1024).scan()
        XCTAssertEqual(folders.items.map(\.name), ["big-folder"])
        let all = ChildFolderScanner(category: .watchedFolders, parent: parent, minimumBytes: 32 * 1024, includeFiles: true).scan()
        XCTAssertEqual(all.items.map(\.name).sorted(), ["big-folder", "big.bin"])
    }

    func testScanPlanScansEveryAllowedWatchedFolder() throws {
        let home = try makeDir("home")
        try makeDir("one/.cache", bytes: 6_000_000)
        _ = try makeFile("two/run.tar", bytes: 6_000_000)
        try makeDir("two/tiny", bytes: 1024)
        try makeDir("home/in-home", bytes: 6_000_000) // home itself is refused, so this is never listed
        let plan = ScanPlan(projectRoots: [], watchedRoots: [sandbox.appendingPathComponent("one"),
                                                             sandbox.appendingPathComponent("two"), home],
                            locations: Locations(home: home))
        let scans = plan.scan(ScanPlan.group(for: .watchedFolders))
        XCTAssertEqual(scans.map(\.id), [.watchedFolders])
        XCTAssertEqual(scans[0].items.map(\.name).sorted(), [".cache", "run.tar"])
    }

    func testPythonEnvironmentsShareTheProjectWalk() {
        XCTAssertEqual(ScanPlan.group(for: .pythonEnvs), [.nextBuild, .nodeModules, .pythonEnvs])
        XCTAssertEqual(ScanPlan.group(for: .tempFiles), [.tempFiles])
    }

    // MARK: Review fixes: file identity, volumes, whole-tree age, environment contents, refusal list

    /// Ages a folder, everything inside it, and the folder itself last.
    func ageTree(_ url: URL, _ age: TimeInterval) throws {
        let inside = fm.enumerator(at: url, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []
        for child in inside.reversed() { try setAge(child, age) }
        try setAge(url, age)
    }

    func testCleanerRemovesOldTempItemsInTheRealPrivateTmpAndKeepsRefusedOnes() throws {
        let tag = UUID().uuidString
        let shared = URL(fileURLWithPath: "/private/tmp")
        let old = shared.appendingPathComponent("headroom-test-old-\(tag)")
        let spelledTmp = URL(fileURLWithPath: "/tmp/headroom-test-tmp-\(tag)")
        let fresh = shared.appendingPathComponent("headroom-test-fresh-\(tag)")
        defer { for url in [old, spelledTmp, fresh] { try? fm.removeItem(at: url) } }
        for url in [old, spelledTmp, fresh] {
            try fm.createDirectory(at: url, withIntermediateDirectories: false)
            try Data(repeating: 3, count: big).write(to: url.appendingPathComponent("blob.bin"))
        }
        try ageTree(old, 2 * day)
        try ageTree(spelledTmp, 2 * day)

        let scanned = TempFilesScanner(directories: [shared]).scan().items.filter { $0.name.hasSuffix(tag) }
        XCTAssertEqual(Set(scanned.map(\.name)), [old.lastPathComponent, spelledTmp.lastPathComponent])

        let guardrail = SafetyGuard.standard(projectRoots: [], locations: Locations(home: try makeDir("home")))
        let items = [
            try XCTUnwrap(scanned.first { $0.name == old.lastPathComponent }),
            CleanableItem(category: .tempFiles, url: spelledTmp, name: "tmp spelling", bytes: 1),
            CleanableItem(category: .tempFiles, url: fresh, name: "fresh", bytes: 1),
        ]
        let result = Cleaner(guardrail: guardrail).clean(items)
        XCTAssertEqual(result.cleanedCount, 2, "\(result.failures)")
        XCTAssertEqual(result.failures, [SafetyError.recentlyUsed(fresh.path).description])
        XCTAssertFalse(fm.fileExists(atPath: old.path))
        XCTAssertFalse(fm.fileExists(atPath: spelledTmp.path))
        XCTAssertTrue(fm.fileExists(atPath: fresh.appendingPathComponent("blob.bin").path), "a refused item stays on disk")
    }

    func testTempItemWithARecentlyChangedDeepFileIsSkippedAndRefused() throws {
        let temp = try makeDir("T")
        let item = try makeOld("T/tmp.deep", bytes: big, age: 3 * day)
        try makeDir("T/tmp.deep/a/b/c")
        try ageTree(item, 3 * day)
        let locations = Locations(home: try makeDir("home"), temp: temp, sharedTemp: try makeDir("S"))
        let guardrail = SafetyGuard.standard(projectRoots: [], locations: locations)
        XCTAssertEqual(TempFilesScanner(directories: [temp]).scan().items.count, 1)
        XCTAssertNoThrow(try guardrail.validate(item, category: .tempFiles))

        // Something deep inside is written to: the item is in use again.
        try Data(repeating: 1, count: 10).write(to: item.appendingPathComponent("a/b/c/log.txt"))
        try setAge(item.appendingPathComponent("a/b/c"), 3 * day)
        XCTAssertTrue(TempFilesScanner(directories: [temp]).scan().items.isEmpty)
        XCTAssertThrowsError(try guardrail.validate(item, category: .tempFiles)) {
            XCTAssertEqual($0 as? SafetyError, .recentlyUsed(item.path))
        }
    }

    func testTempTreeWalkGivesUpAtItsLimit() throws {
        let item = try makeDir("T/tmp.many")
        for i in 0..<10 { _ = try makeFile("T/tmp.many/f\(i)") }
        try ageTree(item, 3 * day)
        XCTAssertNotNil(TempFilesScanner.lastTouched(item))
        XCTAssertNil(TempFilesScanner.lastTouched(item, limit: 5), "too big to check means in use")
    }

    func testItemsOnAnotherVolumeAreRefused() throws {
        let data = URL(fileURLWithPath: "/System/Volumes/Data")
        try XCTSkipUnless(fm.fileExists(atPath: data.path), "needs the macOS Data volume")
        XCTAssertFalse(SafetyGuard.isOnParentVolume(data), "a volume of the same volume group")
        let vm = URL(fileURLWithPath: "/System/Volumes/VM")
        if fm.fileExists(atPath: vm.path) { XCTAssertFalse(SafetyGuard.isOnParentVolume(vm), "a volume with its own device") }
        XCTAssertFalse(SafetyGuard.isOnParentVolume(URL(fileURLWithPath: "/")))
        XCTAssertTrue(SafetyGuard.isOnParentVolume(try makeDir("plain")))
        let guardrail = SafetyGuard(scopes: [.watchedFolders: Scope(roots: [URL(fileURLWithPath: "/System/Volumes")],
                                                                    directChildOnly: true)])
        XCTAssertThrowsError(try guardrail.validate(data, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .otherVolume(data.path))
        }
    }

    func testVenvCreatedInAProjectRootIsNotAnEnvironment() throws {
        // `python -m venv .` in a project: the layout is there, but so is the project.
        let project = try makeVenv("proj")
        _ = try makeFile("proj/requirements.txt")
        _ = try makeFile("proj/app.py")
        XCTAssertFalse(SafetyGuard.isPythonEnvironment(project))
        XCTAssertTrue(ProjectScanner(roots: [sandbox]).scan().pythonEnvs.items.isEmpty)
        XCTAssertThrowsError(try SafetyGuard(allowedRoots: [sandbox]).validate(project, category: .pythonEnvs)) {
            XCTAssertEqual($0 as? SafetyError, .unexpectedName(project.path))
        }
    }

    func testEnvironmentTopLevelMayHoldOnlyKnownEntries() throws {
        let env = try makeVenv("a/.venv")
        for folder in ["lib64", "include", "share", "etc"] { try makeDir("a/.venv/\(folder)") }
        for file in [".gitignore", "CACHEDIR.TAG"] { _ = try makeFile("a/.venv/\(file)") }
        XCTAssertTrue(SafetyGuard.isPythonEnvironment(env))
        _ = try makeFile("a/.venv/README.md")
        XCTAssertFalse(SafetyGuard.isPythonEnvironment(env))
    }

    func testWatchedFoldersSeeThroughPathSpellings() throws {
        let home = try makeDir("home")
        let documents = try makeDir("home/Documents")
        try makeDir("home/x")
        XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: home.path + "/"), home: home), "trailing slash")
        XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: documents.path + "/.."), home: home), "Documents/..")
        XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: home.path + "/x/.."), home: home), "x/..")
        XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: documents.path.uppercased()), home: home), "letter case")
        let linkToHome = sandbox.appendingPathComponent("link-to-home")
        try fm.createSymbolicLink(at: linkToHome, withDestinationURL: home)
        XCTAssertFalse(WatchedFolders.isAllowed(linkToHome, home: home), "a link to home")
        XCTAssertFalse(WatchedFolders.isAllowed(linkToHome.appendingPathComponent("Documents"), home: home), "through a linked parent")
        XCTAssertTrue(WatchedFolders.isAllowed(linkToHome.appendingPathComponent("x"), home: home), "an ordinary folder through a link")

        let realHome = URL(fileURLWithPath: NSHomeDirectory())
        let firmlinked = URL(fileURLWithPath: "/System/Volumes/Data" + realHome.path)
        if fm.fileExists(atPath: firmlinked.path) {
            XCTAssertFalse(WatchedFolders.isAllowed(firmlinked), "home through the Data volume")
            XCTAssertFalse(WatchedFolders.isAllowed(firmlinked.appendingPathComponent("Documents")), "Documents through the Data volume")
            XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: "/System/Volumes/Data/Users")), "/Users through the Data volume")
        }
    }

    func testWatchedFoldersRefusePersonalCategoryAndProjectFolders() throws {
        let home = try makeDir("home")
        for name in ["Pictures", "Music", "Movies", "Public", "Library", "Library/Caches", "Library/Application Support",
                     "Library/Mobile Documents", "Library/Caches", ".cache"] {
            XCTAssertFalse(WatchedFolders.isAllowed(try makeDir("home/\(name)"), home: home), name)
        }
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("home/Library/Caches/com.example.tool"), home: home))
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("home/Library/Caches/com.example.tool/runs"), home: home))
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("home/.cache/tool"), home: home))

        let temp = URL(fileURLWithPath: NSTemporaryDirectory())
        for url in [temp, temp.deletingLastPathComponent(), URL(fileURLWithPath: "/private/tmp"), URL(fileURLWithPath: "/tmp"),
                    URL(fileURLWithPath: "/private/var/folders")] {
            XCTAssertFalse(WatchedFolders.isAllowed(url, home: home), url.path)
        }
        for path in ["/opt", "/opt/homebrew", "/usr/local", "/Volumes", "/System/Volumes", "/System/Library", "/Library/Caches"] {
            XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: path), home: home), path)
        }

        let projects = try makeDir("projects")
        let app = try makeDir("projects/app")
        XCTAssertFalse(WatchedFolders.isAllowed(projects, home: home, projectRoots: [app]), "contains a project folder")
        XCTAssertFalse(WatchedFolders.isAllowed(app, home: home, projectRoots: [app]), "is a project folder")
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("projects/app/.build-cache"), home: home, projectRoots: [app]))
        let child = try makeDir("projects/app/src", bytes: 1024)
        let guardrail = SafetyGuard.standard(projectRoots: [app], watchedRoots: [app], locations: Locations(home: home))
        XCTAssertThrowsError(try guardrail.validate(child, category: .watchedFolders))
        XCTAssertFalse(WatchedFolders.isAllowed(sandbox.appendingPathComponent("missing"), home: home), "a missing folder")
    }

    func testGuardRefusesDotAndDotDotItems() throws {
        let watched = try makeDir("watched/sub")
        let guardrail = SafetyGuard.standard(projectRoots: [], watchedRoots: [watched], locations: Locations(home: try makeDir("home")))
        for name in ["..", "."] {
            let url = URL(fileURLWithPath: watched.path + "/" + name)
            XCTAssertThrowsError(try guardrail.validate(url, category: .watchedFolders), name) {
                XCTAssertEqual($0 as? SafetyError, .unexpectedName(url.path))
            }
        }
        XCTAssertTrue(fm.fileExists(atPath: watched.path))
    }

    func testNestedWatchedFolderIsNeverAnItem() throws {
        let home = try makeDir("home")
        let outer = try makeDir("outer")
        let inner = try makeDir("outer/inner", bytes: 6_000_000)
        let plan = ScanPlan(projectRoots: [], watchedRoots: [outer, inner], locations: Locations(home: home))
        XCTAssertEqual(plan.scan([.watchedFolders])[0].items.map(\.name), ["blob.bin"])
        let guardrail = SafetyGuard.standard(projectRoots: [], watchedRoots: [outer, inner], locations: Locations(home: home))
        XCTAssertThrowsError(try guardrail.validate(inner, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .isRoot(inner.path))
        }
    }

    // MARK: Review fixes 2: root snapshots, ownership, checks just before removal

    func testGuardRefusesItemsWhoseRootBecameALinkAfterItWasBuilt() throws {
        let root = try makeDir("R")
        let item = try makeDir("R/x", bytes: 1024)
        let guardrail = SafetyGuard(scopes: [.watchedFolders: Scope(roots: [root], directChildOnly: true)])
        XCTAssertNoThrow(try guardrail.validate(item, category: .watchedFolders))

        // The root is swapped for a link to the very same folder: the parent still matches, but the root changed.
        let moved = sandbox.appendingPathComponent("R-moved")
        try fm.moveItem(at: root, to: moved)
        try fm.createSymbolicLink(at: root, withDestinationURL: moved)
        XCTAssertThrowsError(try guardrail.validate(item, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .rootChanged(item.path))
        }

        // The root is replaced by another folder: nothing in it was ever in scope.
        try fm.removeItem(at: root)
        let replacement = try makeDir("R/x", bytes: 1024)
        XCTAssertThrowsError(try guardrail.validate(replacement, category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .outsideAllowedRoots(replacement.path))
        }
        XCTAssertTrue(fm.fileExists(atPath: moved.appendingPathComponent("x/blob.bin").path))
    }

    func testGuardRefusesARootThatIsALinkWhenBuilt() throws {
        let real = try makeDir("real")
        let item = try makeDir("real/x", bytes: 1024)
        let link = sandbox.appendingPathComponent("link")
        try fm.createSymbolicLink(at: link, withDestinationURL: real)
        let guardrail = SafetyGuard(scopes: [.watchedFolders: Scope(roots: [link], directChildOnly: true)])
        XCTAssertThrowsError(try guardrail.validate(link.appendingPathComponent("x"), category: .watchedFolders)) {
            XCTAssertEqual($0 as? SafetyError, .rootChanged(link.appendingPathComponent("x").path))
        }
        XCTAssertTrue(fm.fileExists(atPath: item.path))
    }

    func testWatchedFoldersMustBeYoursAndNotOpenToOthers() throws {
        let home = try makeDir("home")
        let open = try makeDir("open")
        try fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: open.path)
        XCTAssertFalse(WatchedFolders.isAllowed(open, home: home), "world-writable")
        XCTAssertFalse(WatchedFolders.isAllowed(try makeDir("open/inside"), home: home), "inside a world-writable folder")
        let sticky = try makeDir("sticky")
        let inside = try makeDir("sticky/inside")
        try fm.setAttributes([.posixPermissions: 0o1755], ofItemAtPath: sticky.path)
        XCTAssertFalse(WatchedFolders.isAllowed(inside, home: home), "inside a sticky folder")

        let tag = UUID().uuidString
        let inTmp = URL(fileURLWithPath: "/private/tmp/headroom-test-watch-\(tag)")
        try fm.createDirectory(at: inTmp, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: inTmp) }
        XCTAssertFalse(WatchedFolders.isAllowed(inTmp, home: home), "inside /private/tmp, which is sticky")

        XCTAssertFalse(WatchedFolders.isAllowed(URL(fileURLWithPath: "/Library/Fonts"), home: home), "owned by another user")
        XCTAssertTrue(WatchedFolders.isAllowed(try makeDir("mine"), home: home))
    }

    func testCleanerChecksEachItemAgainJustBeforeRemovingIt() throws {
        let home = try makeDir("home")
        let watched = try makeDir("watched")
        try makeDir("watched/a", bytes: 6_000_000)
        try makeDir("watched/b", bytes: 6_000_000)
        let important = try makeDir("important", bytes: 1024)
        let items = ScanPlan(projectRoots: [], watchedRoots: [watched], locations: Locations(home: home))
            .scan([.watchedFolders])[0].items
        XCTAssertEqual(items.map(\.name).sorted(), ["a", "b"])

        // Between the scan and the click, b becomes a link to something that must not be removed.
        let b = watched.appendingPathComponent("b")
        try fm.removeItem(at: b)
        try fm.createSymbolicLink(at: b, withDestinationURL: important)

        let guardrail = SafetyGuard.standard(projectRoots: [], watchedRoots: [watched], locations: Locations(home: home))
        let result = Cleaner(guardrail: guardrail).clean(items)
        XCTAssertEqual(result.cleanedCount, 1)
        XCTAssertEqual(result.failures, [SafetyError.symlink(b.path).description])
        XCTAssertFalse(fm.fileExists(atPath: watched.appendingPathComponent("a").path))
        XCTAssertTrue(fm.fileExists(atPath: important.appendingPathComponent("blob.bin").path))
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
