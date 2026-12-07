import XCTest

@MainActor
final class TaskbarPinOrderTests: XCTestCase {

    /// 실제 고정 목록과 분리된 저장 도메인을 만들고 테스트 종료 시 제거.
    private func makeDefaults() -> UserDefaults {
        let suite = "test-messaging-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeStore(_ ids: [String], defaults: UserDefaults? = nil) -> KeptAppStore {
        let d = defaults ?? makeDefaults()
        d.set(true, forKey: KeptAppStore.finderSeedKey)
        let store = KeptAppStore(defaults: d)
        for id in ids { store.add(id) }
        return store
    }

    // MARK: - reorder

    func testReorderBeforeAndAfterTarget() {
        let store = makeStore(["a", "b", "c"])
        store.reorder(draggedID: "c", relativeTo: "a", after: false)
        XCTAssertEqual(store.bundleIDs, ["c", "a", "b"])
        store.reorder(draggedID: "c", relativeTo: "b", after: true)
        XCTAssertEqual(store.bundleIDs, ["a", "b", "c"])
    }

    func testReorderToHeadAndTail() {
        let store = makeStore(["a", "b", "c"])
        store.reorder(draggedID: "b", relativeTo: "a", after: false)
        XCTAssertEqual(store.bundleIDs, ["b", "a", "c"])
        store.reorder(draggedID: "b", relativeTo: "c", after: true)
        XCTAssertEqual(store.bundleIDs, ["a", "c", "b"])
    }

    func testReorderMiddle() {
        let store = makeStore(["a", "b", "c", "d"])
        store.reorder(draggedID: "d", relativeTo: "b", after: false)
        XCTAssertEqual(store.bundleIDs, ["a", "d", "b", "c"])
    }

    func testReorderOntoSelfIsNoOp() {
        let store = makeStore(["a", "b"])
        store.reorder(draggedID: "a", relativeTo: "a", after: true)
        XCTAssertEqual(store.bundleIDs, ["a", "b"])
    }

    func testReorderUnknownIDsAreNoOp() {
        let store = makeStore(["a", "b"])
        store.reorder(draggedID: "ghost", relativeTo: "a", after: true)
        XCTAssertEqual(store.bundleIDs, ["a", "b"])
        store.reorder(draggedID: "a", relativeTo: "ghost", after: true)
        XCTAssertEqual(store.bundleIDs, ["a", "b"])
    }

    /// 다른 고정 앱끼리는 기존 상대 순서를 유지.
    func testUntouchedPinsKeepRelativePosition() {
        let store = makeStore(["a", "hidden", "b"])
        store.reorder(draggedID: "a", relativeTo: "b", after: true)
        XCTAssertEqual(store.bundleIDs, ["hidden", "b", "a"])
    }

    func testReorderPersistsAcrossReload() {
        let defaults = makeDefaults()
        let store = makeStore(["a", "b", "c"], defaults: defaults)
        store.reorder(draggedID: "c", relativeTo: "a", after: false)
        let reloaded = KeptAppStore(defaults: defaults)
        XCTAssertEqual(reloaded.bundleIDs, ["c", "a", "b"])
    }

    func testTaskAndPinOrdersPersistIndependentlyWithWindowlessUnpinnedTask() {
        let defaults = makeDefaults()
        let pins = makeStore(["a", "b"], defaults: defaults)
        let tasks = StripOrderStore(defaults: defaults, keptIDsProvider: { Set(pins.bundleIDs) })
        let natural = ["tabgrp-a", "tabgrp-b", "app-other"]
        let keys = ["tabgrp-a": "a", "tabgrp-b": "b", "app-other": "other"]
        tasks.sync(current: natural, appKeyOf: keys)
        tasks.reorder(draggedID: "app-other", relativeTo: "tabgrp-a", after: false, current: natural)
        pins.reorder(draggedID: "b", relativeTo: "a", after: false)
        let reloaded = KeptAppStore(defaults: defaults)
        XCTAssertEqual(reloaded.bundleIDs, ["b", "a"])
        let restored = StripOrderStore(defaults: defaults, keptIDsProvider: { Set(reloaded.bundleIDs) })
        XCTAssertEqual(restored.reconciled(current: natural, appKeyOf: keys), ["app-other", "tabgrp-a", "tabgrp-b"])
    }

    func testMigrationUsesOldZoneAndTaskOrderOnceWithoutRestoringRemovedPins() {
        let d = makeDefaults()
        d.set(true, forKey: KeptAppStore.finderSeedKey)
        d.set(["x", "b", "z", "a"], forKey: KeptAppStore.defaultsKey)
        d.set(["z", "removed", "x"], forKey: "messagingBundleIDsV2")
        d.set(["a", "b", "removed"], forKey: "stripKeptAppOrderV1")
        let store = KeptAppStore(defaults: d)
        XCTAssertEqual(store.bundleIDs, ["z", "x", "a", "b"])
        store.reorder(draggedID: "b", relativeTo: "z", after: false)
        store.toggle("x")
        XCTAssertEqual(KeptAppStore(defaults: d).bundleIDs, ["b", "z", "a"])
    }
}
