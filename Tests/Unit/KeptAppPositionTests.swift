import XCTest

@testable import Taskbar

@MainActor
final class KeptAppPositionTests: XCTestCase {

    /// 경과 시간에 따라 슬롯 기억이 만료되는 조건을 제어.
    private final class TimeBox {
        var time: Date
        init(_ time: Date) { self.time = time }
    }

    /// 테스트마다 저장 도메인과 시계를 분리하고 종료 시 저장값 제거.
    private func makeStore(timeBox: TimeBox, keptIDs: Set<String> = []) -> StripOrderStore {
        let suite = "test-kept-pos-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.removePersistentDomain(forName: suite)
        return StripOrderStore(
            defaults: defaults,
            now: { timeBox.time },
            keptIDsProvider: { keptIDs }
        )
    }

    // MARK: - 앱 종료 후 가장 오른쪽 창의 위치 계승

    func testExitPlaceholderInheritsRightmostWindowPosition() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        // com.app의 두 창이 기존 순서에 배치된 상태.
        store.sync(
            current: ["tabgrp-100-s1", "tabgrp-100-s2"],
            appKeyOf: ["tabgrp-100-s1": "com.app", "tabgrp-100-s2": "com.app"]
        )
        // 앱 종료 후 DockStripView가 창 없는 작업을 삽입하는 상황 재현.
        store.sync(
            current: ["app-com.app"],
            appKeyOf: ["app-com.app": "com.app"]
        )
        // 유예 중에는 tabgrp-*를 기억하고 가장 오른쪽 창 뒤에 창 없는 작업을 삽입.
        XCTAssertEqual(store.liveOrder, ["tabgrp-100-s1", "tabgrp-100-s2", "app-com.app"])
        XCTAssertEqual(
            store.reconciled(
                current: ["app-com.app"],
                appKeyOf: ["app-com.app": "com.app"]
            ),
            ["app-com.app"]
        )
    }

    // MARK: - 유예 시간 만료 후 창 없는 작업의 위치 유지

    func testGraceExpiresPlaceholderStaysInPlace() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-100-s1", "tabgrp-100-s2", "tabgrp-300-s1"],
            appKeyOf: [
                "tabgrp-100-s1": "com.app", "tabgrp-100-s2": "com.app",
                "tabgrp-300-s1": "com.other",
            ]
        )
        store.sync(
            current: ["app-com.app", "tabgrp-300-s1"],
            appKeyOf: ["app-com.app": "com.app", "tabgrp-300-s1": "com.other"]
        )
        XCTAssertEqual(
            store.liveOrder,
            ["tabgrp-100-s1", "tabgrp-100-s2", "app-com.app", "tabgrp-300-s1"]
        )
        // 5초 유예 시간을 넘겨 이전 창의 자리 기억 만료.
        timeBox.time = Date().addingTimeInterval(6)
        store.sync(
            current: ["app-com.app", "tabgrp-300-s1"],
            appKeyOf: ["app-com.app": "com.app", "tabgrp-300-s1": "com.other"]
        )
        XCTAssertEqual(store.liveOrder, ["app-com.app", "tabgrp-300-s1"])
        XCTAssertEqual(
            store.reconciled(
                current: ["app-com.app", "tabgrp-300-s1"],
                appKeyOf: [
                    "app-com.app": "com.app",
                    "tabgrp-300-s1": "com.other",
                ]
            ),
            ["app-com.app", "tabgrp-300-s1"]
        )
    }

    // MARK: - 창 없는 작업을 다시 열 때 원래 위치에 창 복원

    func testLaunchFromPlaceholderInsertsNextToIt() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-100-s1", "tabgrp-100-s2"],
            appKeyOf: ["tabgrp-100-s1": "com.app", "tabgrp-100-s2": "com.app"]
        )
        // 앱 종료로 실제 창을 창 없는 작업으로 교체.
        store.sync(
            current: ["app-com.app"],
            appKeyOf: ["app-com.app": "com.app"]
        )
        // 유예 시간을 넘겨 이전 창의 자리 기억 만료.
        timeBox.time = Date().addingTimeInterval(6)
        store.sync(
            current: ["app-com.app"],
            appKeyOf: ["app-com.app": "com.app"]
        )
        // 새 창은 기억한 appKey(com.app)를 따라 같은 앱의 창 없는 작업 뒤에 삽입.
        store.sync(
            current: ["app-com.app", "tabgrp-100-s3"],
            appKeyOf: ["app-com.app": "com.app", "tabgrp-100-s3": "com.app"]
        )
        let reconciled = store.reconciled(
            current: ["app-com.app", "tabgrp-100-s3"],
            appKeyOf: ["app-com.app": "com.app", "tabgrp-100-s3": "com.app"]
        )
        XCTAssertEqual(reconciled, ["app-com.app", "tabgrp-100-s3"])
        // 실제 창이 나타나면 창 없는 작업의 삽입 중단.
        store.sync(
            current: ["tabgrp-100-s3"],
            appKeyOf: ["tabgrp-100-s3": "com.app"]
        )
        // app-com.app은 유예 중이므로 liveOrder에 잠시 유지.
        XCTAssertEqual(store.liveOrder, ["app-com.app", "tabgrp-100-s3"])
        XCTAssertEqual(
            store.reconciled(
                current: ["tabgrp-100-s3"],
                appKeyOf: ["tabgrp-100-s3": "com.app"]
            ),
            ["tabgrp-100-s3"]
        )
    }

    // MARK: - 여러 고정 앱을 번갈아 종료·재실행할 때 각 앱의 위치 유지

    func testMultipleKeptAppsNoCrossContamination() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        // 두 앱의 창이 서로 섞인 기존 순서.
        store.sync(
            current: ["tabgrp-100-s1", "tabgrp-200-s1", "tabgrp-100-s2"],
            appKeyOf: ["tabgrp-100-s1": "com.a", "tabgrp-200-s1": "com.b", "tabgrp-100-s2": "com.a"]
        )
        // 앱 A 종료 후 창 없는 작업으로 교체.
        store.sync(
            current: ["tabgrp-200-s1", "app-com.a"],
            appKeyOf: ["tabgrp-200-s1": "com.b", "app-com.a": "com.a"]
        )
        // tabgrp-100-*의 자리 기억 만료.
        timeBox.time = Date().addingTimeInterval(6)
        store.sync(
            current: ["tabgrp-200-s1", "app-com.a"],
            appKeyOf: ["tabgrp-200-s1": "com.b", "app-com.a": "com.a"]
        )
        // 앱 B 종료 후 창 없는 작업으로 교체.
        store.sync(
            current: ["app-com.a", "app-com.b"],
            appKeyOf: ["app-com.a": "com.a", "app-com.b": "com.b"]
        )
        // tabgrp-200-s1의 자리 기억 만료.
        timeBox.time = Date().addingTimeInterval(12)
        store.sync(
            current: ["app-com.a", "app-com.b"],
            appKeyOf: ["app-com.a": "com.a", "app-com.b": "com.b"]
        )
        // 기존 창 배치를 따라 창 없는 작업도 A, B 순서 유지.
        let reconciled = store.reconciled(
            current: ["app-com.a", "app-com.b"],
            appKeyOf: ["app-com.a": "com.a", "app-com.b": "com.b"]
        )
        XCTAssertEqual(reconciled, ["app-com.a", "app-com.b"])
        // 앱 A 재실행 시 app-com.a 옆에 새 창 삽입.
        store.sync(
            current: ["app-com.a", "tabgrp-100-s3", "app-com.b"],
            appKeyOf: ["app-com.a": "com.a", "tabgrp-100-s3": "com.a", "app-com.b": "com.b"]
        )
        let reconciled2 = store.reconciled(
            current: ["app-com.a", "tabgrp-100-s3", "app-com.b"],
            appKeyOf: ["app-com.a": "com.a", "tabgrp-100-s3": "com.a", "app-com.b": "com.b"]
        )
        XCTAssertEqual(reconciled2, ["app-com.a", "tabgrp-100-s3", "app-com.b"])
    }

    // MARK: - 더 이상 쓰지 않는 앱 키 정리

    func testStickyAppKeyPruning() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-100-s1", "tabgrp-300-s1"],
            appKeyOf: ["tabgrp-100-s1": "com.app", "tabgrp-300-s1": "com.other"]
        )
        store.sync(
            current: ["tabgrp-300-s1"],
            appKeyOf: ["tabgrp-300-s1": "com.other"]
        )
        timeBox.time = Date().addingTimeInterval(6)
        store.sync(
            current: ["tabgrp-300-s1"],
            appKeyOf: ["tabgrp-300-s1": "com.other"]
        )
        XCTAssertEqual(store.liveOrder, ["tabgrp-300-s1"])
        store.sync(
            current: ["tabgrp-300-s1", "tabgrp-100-s2"],
            appKeyOf: ["tabgrp-300-s1": "com.other", "tabgrp-100-s2": "com.app"]
        )
        XCTAssertEqual(store.liveOrder, ["tabgrp-300-s1", "tabgrp-100-s2"])
    }

    // MARK: - 저장 가능한 작업 ID 선별

    func testPersistableLiveOrderIncludesWindowlessAppsRegardlessOfPinning() {
        let order = ["tabgrp-1-s1", "app-com.kept", "app-com.notkept", "tabgrp-2-s1"]
        let result = StripOrdering.persistableLiveOrder(order)
        XCTAssertEqual(result, order)
    }

    func testPersistableLiveOrderRejectsIncompleteOrTransientIDs() {
        let order = ["tabgrp-1-s1", "app-", "cgw-35", "tabgrp-", "tabgrp-2-s1"]
        let result = StripOrdering.persistableLiveOrder(order)
        XCTAssertEqual(result, ["tabgrp-1-s1", "tabgrp-2-s1"])
    }

    // MARK: - 재시동 후 고정 앱별 작업 순서 복원

    func testDifferentBootRestoresRunningKeptAppsAsStableBlocks() {
        let suite = "test-kept-cross-boot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.removePersistentDomain(forName: suite)
        defaults.set(["com.b", "com.a"], forKey: "stripKeptAppOrderV1")
        defaults.set(["tabgrp-old-a", "tabgrp-old-b"], forKey: "stripLiveOrder")
        defaults.set(1, forKey: "stripLiveOrderBootTime")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { ["com.a", "com.b"] },
            stableKeptOrderProvider: { ["com.a", "com.b"] },
            bootTimeProvider: { 2 }
        )
        let current = ["tabgrp-new-a", "tabgrp-temp", "tabgrp-new-b1", "tabgrp-new-b2"]
        let keys = [
            "tabgrp-new-a": "com.a",
            "tabgrp-temp": "com.temp",
            "tabgrp-new-b1": "com.b",
            "tabgrp-new-b2": "com.b",
        ]

        XCTAssertEqual(
            store.reconciled(current: current, appKeyOf: keys),
            ["tabgrp-new-b1", "tabgrp-new-b2", "tabgrp-new-a", "tabgrp-temp"]
        )
        store.sync(current: current, appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["tabgrp-new-b1", "tabgrp-new-b2", "tabgrp-new-a", "tabgrp-temp"])
    }

    func testColdStartPlacesRankedTasksBeforeUnrankedApps() {
        let suite = "test-kept-message-head-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["com.kept"], forKey: "stripKeptAppOrderV1")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { ["com.kept", "com.message"] },
            stableKeptOrderProvider: { ["com.kept"] },
            bootTimeProvider: { 2 }
        )
        let current = ["tabgrp-temp", "tabgrp-kept", "tabgrp-message"]
        let keys = [
            "tabgrp-temp": "com.temp",
            "tabgrp-kept": "com.kept",
            "tabgrp-message": "com.message",
        ]
        XCTAssertEqual(
            store.reconciled(current: current, appKeyOf: keys),
            ["tabgrp-kept", "tabgrp-temp", "tabgrp-message"]
        )
    }

    func testStableRankStillAppliesToWindowsArrivingAfterTheFirstSync() {
        let suite = "test-kept-late-arrival-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.removePersistentDomain(forName: suite)
        defaults.set(["com.a", "com.b"], forKey: "stripKeptAppOrderV1")
        defaults.set(["tabgrp-old"], forKey: "stripLiveOrder")
        defaults.set(1, forKey: "stripLiveOrderBootTime")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { ["com.a", "com.b"] },
            stableKeptOrderProvider: { ["com.a", "com.b"] },
            bootTimeProvider: { 2 }
        )

        let firstKeys = ["app-com.a": "com.a", "tabgrp-temp": "com.temp"]
        store.sync(current: ["app-com.a", "tabgrp-temp"], appKeyOf: firstKeys)
        XCTAssertEqual(store.liveOrder, ["app-com.a", "tabgrp-temp"])

        let lateCurrent = ["app-com.a", "tabgrp-temp", "tabgrp-b1"]
        let lateKeys = firstKeys.merging(["tabgrp-b1": "com.b"]) { _, new in new }
        XCTAssertEqual(
            store.reconciled(current: lateCurrent, appKeyOf: lateKeys),
            ["app-com.a", "tabgrp-b1", "tabgrp-temp"],
            "첫 프레임이 저장소 갱신 후의 순서와 일치해야 함"
        )
        store.sync(current: lateCurrent, appKeyOf: lateKeys)
        XCTAssertEqual(store.liveOrder, ["app-com.a", "tabgrp-b1", "tabgrp-temp"])
    }

    func testSameBootKeepsExactChipOrderInsteadOfRebuildingBlocks() {
        let suite = "test-kept-same-boot-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["com.kept"], forKey: "stripKeptAppOrderV1")
        defaults.set(["tabgrp-temp", "tabgrp-kept"], forKey: "stripLiveOrder")
        defaults.set(7, forKey: "stripLiveOrderBootTime")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { ["com.kept"] },
            stableKeptOrderProvider: { ["com.kept"] },
            bootTimeProvider: { 7 }
        )
        XCTAssertEqual(
            store.reconciled(
                current: ["tabgrp-kept", "tabgrp-temp"],
                appKeyOf: ["tabgrp-kept": "com.kept", "tabgrp-temp": "com.temp"]
            ),
            ["tabgrp-temp", "tabgrp-kept"]
        )
    }

    func testStableOrderMigratesLegacyPlaceholdersAndAppendsKeptStoreOrder() {
        let suite = "test-kept-migration-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["tabgrp-old", "app-com.b", "app-com.a"], forKey: "stripLiveOrder")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { ["com.a", "com.b", "com.c"] },
            stableKeptOrderProvider: { ["com.a", "com.b", "com.c"] },
            bootTimeProvider: { 2 }
        )
        XCTAssertEqual(store.stableKeptAppOrder, ["com.b", "com.a", "com.c"])
    }

    func testExistingEmptyStableArchiveIsRepairedBeforeFirstColdRender() {
        let suite = "test-kept-empty-stable-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([String](), forKey: "stripKeptAppOrderV1")
        defaults.set(1, forKey: "stripLiveOrderBootTime")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { ["com.a", "com.b"] },
            stableKeptOrderProvider: { ["com.b", "com.a"] },
            bootTimeProvider: { 2 }
        )
        let current = ["temp", "a", "b"]
        let keys = ["temp": "com.temp", "a": "com.a", "b": "com.b"]
        XCTAssertEqual(store.stableKeptAppOrder, ["com.b", "com.a"])
        XCTAssertEqual(store.reconciled(current: current, appKeyOf: keys), ["b", "a", "temp"])
    }

    func testStableOrderFollowsDragAndPrunesCancelledKeep() {
        final class MembershipBox { var order = ["com.a", "com.b"] }
        let membership = MembershipBox()
        let suite = "test-kept-stable-drag-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(membership.order, forKey: "stripKeptAppOrderV1")
        let store = StripOrderStore(
            defaults: defaults,
            keptIDsProvider: { Set(membership.order) },
            stableKeptOrderProvider: { membership.order },
            bootTimeProvider: { 2 }
        )
        let keys = ["tabgrp-a": "com.a", "tabgrp-b": "com.b"]
        store.sync(current: ["tabgrp-a", "tabgrp-b"], appKeyOf: keys)
        store.reorder(
            draggedID: "tabgrp-b",
            relativeTo: "tabgrp-a",
            after: false,
            current: ["tabgrp-a", "tabgrp-b"]
        )
        XCTAssertEqual(store.stableKeptAppOrder, ["com.b", "com.a"])

        membership.order = ["com.a"]
        store.sync(current: ["tabgrp-b", "tabgrp-a"], appKeyOf: keys)
        XCTAssertEqual(store.stableKeptAppOrder, ["com.a"])
    }

    func testReconcileTraceReportsActualPlacementBranches() {
        let result = StripOrdering.reconcileWithTrace(
            remembered: ["a1"],
            current: ["a1", "a2", "message", "tail"],
            appKeyOf: ["a1": "a", "a2": "a", "message": "msg", "tail": "tail"]
        )
        XCTAssertEqual(result.order, ["a1", "a2", "message", "tail"])
        XCTAssertEqual(result.placements.map(\.reason), [.sameAppSibling, .tail, .tail])
    }

    // MARK: - 동기화 전 첫 화면의 작업 위치
    //

    /// 새 스냅샷으로 그리는 첫 프레임도 저장소 갱신 후의 순서와 일치.
    func testExitFirstFramePreSyncKeepsPosition() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-A", "tabgrp-K", "tabgrp-B"],
            appKeyOf: ["tabgrp-A": "com.a", "tabgrp-K": "com.k", "tabgrp-B": "com.b"]
        )
        let firstFrame = store.reconciled(
            current: ["tabgrp-A", "app-com.k", "tabgrp-B"],
            appKeyOf: ["tabgrp-A": "com.a", "app-com.k": "com.k", "tabgrp-B": "com.b"]
        )
        XCTAssertEqual(firstFrame, ["tabgrp-A", "app-com.k", "tabgrp-B"])
    }

    func testReopenFirstFramePreSyncMatchesPostSync() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-A", "tabgrp-K", "tabgrp-B"],
            appKeyOf: ["tabgrp-A": "com.a", "tabgrp-K": "com.k", "tabgrp-B": "com.b"]
        )
        store.sync(
            current: ["tabgrp-A", "app-com.k", "tabgrp-B"],
            appKeyOf: ["tabgrp-A": "com.a", "app-com.k": "com.k", "tabgrp-B": "com.b"]
        )
        timeBox.time = timeBox.time.addingTimeInterval(6)
        store.sync(
            current: ["tabgrp-A", "app-com.k", "tabgrp-B"],
            appKeyOf: ["tabgrp-A": "com.a", "app-com.k": "com.k", "tabgrp-B": "com.b"]
        )
        XCTAssertEqual(store.liveOrder, ["tabgrp-A", "app-com.k", "tabgrp-B"])
        let keys = ["tabgrp-A": "com.a", "tabgrp-new": "com.k", "tabgrp-B": "com.b"]
        let preSync = store.reconciled(current: ["tabgrp-A", "tabgrp-new", "tabgrp-B"], appKeyOf: keys)
        store.sync(current: ["tabgrp-A", "tabgrp-new", "tabgrp-B"], appKeyOf: keys)
        let postSync = store.reconciled(current: ["tabgrp-A", "tabgrp-new", "tabgrp-B"], appKeyOf: keys)
        XCTAssertEqual(preSync, ["tabgrp-A", "tabgrp-new", "tabgrp-B"])
        XCTAssertEqual(preSync, postSync)
    }

    func testMultiWindowKeptCollapsesToPlaceholderKeepingRank() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-L", "tabgrp-K1", "tabgrp-K2", "tabgrp-R"],
            appKeyOf: [
                "tabgrp-L": "com.l", "tabgrp-K1": "com.k",
                "tabgrp-K2": "com.k", "tabgrp-R": "com.r",
            ]
        )
        let firstFrame = store.reconciled(
            current: ["tabgrp-L", "app-com.k", "tabgrp-R"],
            appKeyOf: ["tabgrp-L": "com.l", "app-com.k": "com.k", "tabgrp-R": "com.r"]
        )
        XCTAssertEqual(firstFrame, ["tabgrp-L", "app-com.k", "tabgrp-R"])
    }

    func testPlainAppNewSeatWithinGraceInheritsPositionFirstFrame() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-L", "tabgrp-K1", "tabgrp-R"],
            appKeyOf: ["tabgrp-L": "com.l", "tabgrp-K1": "com.k", "tabgrp-R": "com.r"]
        )
        store.sync(
            current: ["tabgrp-L", "tabgrp-R"],
            appKeyOf: ["tabgrp-L": "com.l", "tabgrp-R": "com.r"]
        )
        XCTAssertEqual(store.liveOrder, ["tabgrp-L", "tabgrp-K1", "tabgrp-R"])
        timeBox.time = timeBox.time.addingTimeInterval(2)
        let firstFrame = store.reconciled(
            current: ["tabgrp-L", "tabgrp-K2", "tabgrp-R"],
            appKeyOf: ["tabgrp-L": "com.l", "tabgrp-K2": "com.k", "tabgrp-R": "com.r"]
        )
        XCTAssertEqual(firstFrame, ["tabgrp-L", "tabgrp-K2", "tabgrp-R"])
    }

    func testMultipleKeptAppsFirstFrameNoCrossContamination() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        store.sync(
            current: ["tabgrp-A1", "tabgrp-B1", "tabgrp-A2", "tabgrp-C1"],
            appKeyOf: [
                "tabgrp-A1": "com.a", "tabgrp-B1": "com.b",
                "tabgrp-A2": "com.a", "tabgrp-C1": "com.c",
            ]
        )
        let firstFrame = store.reconciled(
            current: ["app-com.a", "app-com.b", "tabgrp-C1"],
            appKeyOf: ["app-com.a": "com.a", "app-com.b": "com.b", "tabgrp-C1": "com.c"]
        )
        XCTAssertEqual(firstFrame, ["app-com.a", "app-com.b", "tabgrp-C1"])
    }
}
