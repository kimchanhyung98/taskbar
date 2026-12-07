import XCTest

@testable import Taskbar

@MainActor
final class RecentAppStoreTests: XCTestCase {
    func testRecordingPausePreservesHistoryAndResumeDoesNotCountPausedApps() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentAppStore(defaults: defaults)
        store.setTracksFrequency(true)
        for id in ["a", "b", "a", "b"] { store.record(id, activated: true) }
        let before = store.bundleIDs
        let frequentBefore = store.frequentAppIDs()
        store.setRecordingEnabled(false)
        for id in ["x", "y", "x", "y"] { store.record(id, activated: true) }
        XCTAssertEqual(store.bundleIDs, before)
        XCTAssertEqual(store.frequentAppIDs(), frequentBefore)
        store.setRecordingEnabled(true)
        store.record("c", activated: true)
        XCTAssertEqual(store.bundleIDs.first, "c")
        XCTAssertFalse(store.frequentAppIDs().contains("x"))
        store.stop()
    }

    func testClearDeletesBothHistoriesAndPendingSaveCannotRestoreThem() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentAppStore(defaults: defaults)
        store.setTracksFrequency(true)
        for id in ["a", "b", "a", "b"] { store.record(id, activated: true) }
        store.clearHistory()
        XCTAssertTrue(store.bundleIDs.isEmpty)
        XCTAssertTrue(store.frequentAppIDs().isEmpty)
        store.stop()
        XCTAssertNil(defaults.object(forKey: "startMenuRecentBundleIDs"))
        XCTAssertNil(defaults.object(forKey: FrequentAppUsage.storageKey))
        let restored = RecentAppStore(defaults: defaults)
        restored.setTracksFrequency(true)
        XCTAssertTrue(restored.frequentAppIDs().isEmpty)
        restored.record("new", activated: true)
        XCTAssertEqual(restored.bundleIDs, ["new"])
        restored.stop()
    }

    func testFrequentRankingCountsOnlyFrontmostChangesWhileEnabledAndSurvivesStop() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentAppStore(defaults: defaults)
        for _ in 0..<3 {
            store.record("disabled.a", activated: true)
            store.record("disabled.b", activated: true)
        }
        store.setTracksFrequency(true)
        store.record("a", activated: true)
        store.record("background")
        store.record("a", activated: true)
        XCTAssertTrue(store.frequentAppIDs().isEmpty)
        store.record("b", activated: true)
        store.record("a", activated: true)
        XCTAssertEqual(store.frequentAppIDs(), ["a"])
        store.setTracksFrequency(false)
        for _ in 0..<3 {
            store.record("background", activated: true)
            store.record("b", activated: true)
        }
        XCTAssertTrue(store.frequentAppIDs().isEmpty)
        XCTAssertNil(defaults.data(forKey: FrequentAppUsage.storageKey))
        store.stop()
        let reloaded = RecentAppStore(defaults: defaults)
        reloaded.setTracksFrequency(true)
        XCTAssertEqual(reloaded.frequentAppIDs(), ["a"])
    }

    func testFrequencyExpiresAtMondayBoundariesAndFavorsMostRecentlyUsedTie() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let usage = FrequentAppUsage(defaults: defaults)
        let monday = Date(timeIntervalSince1970: 4 * 86_400)
        let week: TimeInterval = 7 * 86_400
        usage.beginSession(frontmostApp: "a")
        usage.activate("a", at: monday)
        for (index, id) in ["b", "a", "b", "a"].enumerated() {
            usage.activate(id, at: monday.addingTimeInterval(Double(index + 1)))
        }
        let nextMonday = monday.addingTimeInterval(week)
        usage.activate("b", at: nextMonday)
        usage.activate("a", at: nextMonday.addingTimeInterval(1))
        XCTAssertEqual(usage.rankedIDs(at: monday.addingTimeInterval(4 * week - 1)), ["a", "b"])
        let boundary = monday.addingTimeInterval(4 * week)
        XCTAssertTrue(usage.rankedIDs(at: boundary).isEmpty)
        usage.activate("b", at: boundary)
        XCTAssertEqual(usage.rankedIDs(at: boundary), ["b"])
        usage.flush()
        let reloaded = FrequentAppUsage(defaults: defaults)
        XCTAssertEqual(reloaded.rankedIDs(at: boundary), ["b"])
        XCTAssertTrue(reloaded.rankedIDs(at: boundary.addingTimeInterval(4 * week)).isEmpty)
        reloaded.flush()
        XCTAssertNil(defaults.data(forKey: FrequentAppUsage.storageKey))
    }

    func testBurstOfActivationsSchedulesOneSnapshotAndIdleFlushDoesNotWrite() async throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(FrequencyCountingDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentAppStore(defaults: defaults, saveDelayNanoseconds: 20_000_000)
        store.setTracksFrequency(true)
        let saved = expectation(description: "빈도 기록 일괄 저장")
        defaults.onSave = { saved.fulfill() }
        for index in 0..<10_000 {
            store.record(index.isMultiple(of: 2) ? "a" : "b", activated: true)
        }
        XCTAssertEqual(defaults.writes, 0)
        XCTAssertEqual(defaults.recentWrites, 0)
        await fulfillment(of: [saved], timeout: 3)
        defaults.onSave = nil
        store.stop()
        XCTAssertEqual(defaults.writes, 1)
        XCTAssertEqual(defaults.recentWrites, 1)
        XCTAssertEqual(Set(FrequentAppUsage(defaults: defaults).rankedIDs()), ["a", "b"])
        XCTAssertEqual(RecentAppStore(defaults: defaults).bundleIDs, ["b", "a"])
        let data = try XCTUnwrap(defaults.data(forKey: FrequentAppUsage.storageKey))
        XCTAssertLessThan(data.count, 1024)
    }

    func testRecencyDeduplicatesLimitsAndPersistsRemovals() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = RecentAppStore(limit: 3, defaults: defaults)
        XCTAssertTrue(store.bundleIDs.isEmpty)

        for id in ["a", "b", "c", "a", "", "d"] { store.record(id) }
        XCTAssertEqual(store.bundleIDs, ["d", "a", "c"])
        store.remove("a")
        XCTAssertEqual(RecentAppStore(limit: 3, defaults: defaults).bundleIDs, ["d", "c", "b"])
        store.setLimit(0)
        XCTAssertEqual(store.bundleIDs, ["d"])
        store.remove("b")
        XCTAssertEqual(RecentAppStore(limit: 3, defaults: defaults).bundleIDs, ["d", "c"])

        store.setLimit(11)
        for n in 1...11 { store.record(String(n)) }
        XCTAssertEqual(RecentAppStore(limit: 10, defaults: defaults).bundleIDs, (2...11).reversed().map(String.init))
    }

    func testThemeDisplayLimitPreservesLegacyHistoryAcrossRelaunch() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let key = "startMenuRecentBundleIDs"
        let ids = (1...10).map(String.init)
        defaults.set(["", "1"] + ids + ["extra"], forKey: key)

        let store = RecentAppStore(limit: 10, defaults: defaults)
        XCTAssertEqual(store.bundleIDs, ids)
        store.setLimit(5)
        XCTAssertEqual(store.bundleIDs, Array(ids.prefix(5)))
        XCTAssertEqual(defaults.stringArray(forKey: key), ids)

        let relaunched = RecentAppStore(limit: 5, defaults: defaults)
        relaunched.record("9")
        XCTAssertEqual(relaunched.bundleIDs, ["9", "1", "2", "3", "4"])
        relaunched.setLimit(10)
        XCTAssertEqual(relaunched.bundleIDs, ["9"] + ids.filter { $0 != "9" })
    }

    func testMissingApplicationsDoNotUseUpVisibleSlots() throws {
        let suite = "RecentAppStoreTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let ids = ["gone", "first", "uninstalled", "second", "third"]
        defaults.set(ids, forKey: "startMenuRecentBundleIDs")
        let store = RecentAppStore(limit: 2, defaults: defaults)
        var installed = Set(["first", "second", "third"])
        func visible() -> [String] { store.visibleApps { installed.contains($0) ? $0 : nil } }
        XCTAssertEqual(visible(), ["first", "second"])
        installed.insert("gone")
        XCTAssertEqual(visible(), ["gone", "first"])
        store.setLimit(5)
        XCTAssertEqual(visible(), ["gone", "first", "second", "third"])
        XCTAssertEqual(defaults.stringArray(forKey: "startMenuRecentBundleIDs"), ids)
    }
}

private final class FrequencyCountingDefaults: UserDefaults {
    var writes = 0
    var recentWrites = 0
    var onSave: (() -> Void)?

    override func set(_ value: Any?, forKey key: String) {
        super.set(value, forKey: key)
        if key == "startMenuRecentBundleIDs" { recentWrites += 1 }
        if key == "startMenuFrequentAppWeeks" {
            writes += 1
            onSave?()
        }
    }
}
