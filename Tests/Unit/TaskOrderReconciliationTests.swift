import XCTest

@testable import Taskbar

@MainActor
final class TaskOrderReconciliationTests: XCTestCase {

    private final class TimeBox {
        var time: Date
        init(_ time: Date) { self.time = time }
    }

    /// 순서 저장을 독립 도메인으로 격리하고 주입 시계로 부재 유예 시간 제어.
    private func makeStore(timeBox: TimeBox) -> StripOrderStore {
        let suite = "test-task-order-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return StripOrderStore(defaults: defaults, now: { timeBox.time })
    }

    func testWindowFromNewAppGoesToTail() {
        let result = StripOrdering.reconcile(
            remembered: ["tabgrp-normal"],
            current: ["tabgrp-normal", "tabgrp-msg"],
            appKeyOf: ["tabgrp-normal": "com.normal", "tabgrp-msg": "com.msg"]
        )
        XCTAssertEqual(result, ["tabgrp-normal", "tabgrp-msg"])
    }

    func testNewWindowsFromSameAppKeepAdjacentOrder() {
        let result = StripOrdering.reconcile(
            remembered: ["n1"],
            current: ["n1", "m1", "m2"],
            appKeyOf: ["n1": "com.normal", "m1": "com.msg", "m2": "com.msg"]
        )
        XCTAssertEqual(result, ["n1", "m1", "m2"])
    }

    func testNormalWindowStillGoesEnd() {
        let result = StripOrdering.reconcile(
            remembered: ["m1"],
            current: ["m1", "n1"],
            appKeyOf: ["m1": "com.msg", "n1": "com.normal"]
        )
        XCTAssertEqual(result, ["m1", "n1"])
    }

    func testRememberedWindowKeepsPositionOnReconcile() {
        let result = StripOrdering.reconcile(
            remembered: ["n1", "m1"],
            current: ["n1", "m1"],
            appKeyOf: ["n1": "com.normal", "m1": "com.msg"]
        )
        XCTAssertEqual(result, ["n1", "m1"])
    }

    func testStoreNewWindowLandsAtTail() {
        let store = makeStore(timeBox: TimeBox(Date()))
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        store.sync(
            current: ["n1", "m1"],
            appKeyOf: ["n1": "com.normal", "m1": "com.msg"]
        )
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
    }

    func testStoreNewWindowsFromSameAppStayTogether() {
        let store = makeStore(timeBox: TimeBox(Date()))
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        store.sync(
            current: ["n1", "m1", "m2"],
            appKeyOf: ["n1": "com.normal", "m1": "com.msg", "m2": "com.msg"]
        )
        XCTAssertEqual(store.liveOrder, ["n1", "m1", "m2"])
    }

    func testStoreNormalWindowsUnaffected() {
        let store = makeStore(timeBox: TimeBox(Date()))
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        store.sync(
            current: ["n1", "n2"],
            appKeyOf: ["n1": "com.normal", "n2": "com.other"]
        )
        XCTAssertEqual(store.liveOrder, ["n1", "n2"])
    }

    func testStoreDraggedWindowKeepsPositionOnReappear() {
        let store = makeStore(timeBox: TimeBox(Date()))
        let keys = ["n1": "com.normal", "m1": "com.msg"]
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        store.sync(current: ["n1", "m1"], appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
        store.reorder(draggedID: "m1", relativeTo: "n1", after: false, current: ["n1", "m1"])
        XCTAssertEqual(store.liveOrder, ["m1", "n1"])
        store.sync(current: ["n1", "m1"], appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["m1", "n1"])
    }

    func testBrieflyAbsentWindowReturnsToItsRememberedPosition() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        let keys = ["n1": "com.normal", "m1": "com.msg"]
        store.sync(current: ["n1", "m1"], appKeyOf: keys)
        store.reorder(draggedID: "m1", relativeTo: "n1", after: true, current: ["m1", "n1"])
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
        timeBox.time = timeBox.time.addingTimeInterval(1)
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
        timeBox.time = timeBox.time.addingTimeInterval(1)
        store.sync(current: ["n1", "m1"], appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
    }

    func testReturningIDUsesGraceDeadlineEvenWithoutAnIntermediateSync() {
        let manual = ["app-a", "app-b", "app-c"]
        let grouped = ["app-c", "app-a", "app-b"]
        let keys = ["app-a": "a", "app-b": "b", "app-c": "c"]
        let current = ["app-b", "app-c", "app-a"]
        for delay in [5.0, 5.001] {
            let time = TimeBox(Date())
            let defaults = groupedDefaults(manualOrder: manual)
            defaults.set(grouped, forKey: "stripGroupedLiveOrder")
            let store = StripOrderStore(defaults: defaults, now: { time.time }, bootTimeProvider: { 100 })
            store.sync(current: ["app-b", "app-c"], appKeyOf: keys)
            time.time = time.time.addingTimeInterval(delay)

            let expected = delay == 5 ? manual : current
            let expectedGrouped = delay == 5 ? grouped : ["app-c", "app-b", "app-a"]
            XCTAssertEqual(store.reconciled(current: current, appKeyOf: keys), expected)
            XCTAssertEqual(
                store.reconciled(current: current, appKeyOf: keys, groupTasksByApp: true),
                expectedGrouped
            )
            XCTAssertEqual(store.liveOrder, manual)
            XCTAssertEqual(store.groupedLiveOrder, grouped)

            store.sync(current: current, appKeyOf: keys)
            XCTAssertEqual(store.liveOrder, expected)
            XCTAssertEqual(store.groupedLiveOrder, expectedGrouped)
            XCTAssertEqual(defaults.stringArray(forKey: "stripLiveOrder"), expected)
            XCTAssertEqual(defaults.stringArray(forKey: "stripGroupedLiveOrder"), expectedGrouped)
        }
    }

    func testExpiredGroupDoesNotOverrideStablePinnedOrderOrCreateANewSavedGroup() {
        let time = TimeBox(Date())
        let defaults = groupedDefaults(manualOrder: ["tabgrp-a1", "tabgrp-b1"])
        defaults.set(["tabgrp-b1", "tabgrp-a1"], forKey: "stripGroupedLiveOrder")
        let store = StripOrderStore(
            defaults: defaults,
            now: { time.time },
            stableKeptOrderProvider: { ["a", "b"] },
            bootTimeProvider: { 100 }
        )
        store.sync(current: ["tabgrp-a1", "tabgrp-b1"], appKeyOf: groupedAppKeys)
        store.sync(current: [])
        time.time = time.time.addingTimeInterval(6)
        store.sync(current: ["tabgrp-b1", "tabgrp-a1"], appKeyOf: groupedAppKeys)
        XCTAssertEqual(store.liveOrder, ["tabgrp-a1", "tabgrp-b1"])
        XCTAssertTrue(store.groupedLiveOrder.isEmpty)
    }

    func testDropBeforeSyncKeepsNewPositionOfReturningIDAfterGrace() {
        for grouped in [false, true] {
            let time = TimeBox(Date())
            let store = makeStore(timeBox: time)
            let keys = ["a": "app-a", "b": "app-b", "c": "app-c"]
            store.sync(current: ["a", "b", "c"], appKeyOf: keys)
            store.sync(current: ["b", "c"], appKeyOf: keys)
            time.time = time.time.addingTimeInterval(6)

            let current = ["b", "c", "a"]
            store.reorder(
                draggedID: "c",
                relativeTo: "b",
                after: false,
                current: current,
                appKeyOf: keys,
                groupTasksByApp: grouped
            )
            store.sync(current: current, appKeyOf: keys)
            XCTAssertEqual(store.liveOrder, grouped ? current : ["c", "b", "a"])
            XCTAssertEqual(
                store.reconciled(current: current, appKeyOf: keys, groupTasksByApp: grouped),
                ["c", "b", "a"]
            )
        }
    }

    func testManualReorderPreservesBrieflyAbsentWindowUntilItReturns() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        let keys = ["a": "app-a", "b": "app-b", "c": "app-c"]
        store.sync(current: ["a", "b", "c"], appKeyOf: keys)
        timeBox.time = timeBox.time.addingTimeInterval(1)
        store.sync(current: ["b", "c"], appKeyOf: keys)

        store.reorder(draggedID: "c", relativeTo: "b", after: false, current: ["b", "c"])

        XCTAssertEqual(store.liveOrder, ["a", "c", "b"])
        XCTAssertEqual(store.reconciled(current: ["b", "c"], appKeyOf: keys), ["c", "b"])
        timeBox.time = timeBox.time.addingTimeInterval(1)
        store.sync(current: ["a", "b", "c"], appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["a", "c", "b"])
    }

    func testManualReorderDropsExpiredAbsentWindowMemory() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        let keys = ["a": "app-a", "b": "app-b", "c": "app-c"]
        store.sync(current: ["a", "b", "c"], appKeyOf: keys)
        store.sync(current: ["b", "c"], appKeyOf: keys)
        timeBox.time = timeBox.time.addingTimeInterval(6)

        store.reorder(draggedID: "c", relativeTo: "b", after: false, current: ["b", "c"])

        XCTAssertEqual(store.liveOrder, ["c", "b"])
        store.sync(current: ["a", "b", "c"], appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["c", "b", "a"])
    }

    func testReconciledMatchesSyncForNewWindow() {
        let store = makeStore(timeBox: TimeBox(Date()))
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        let keys = ["n1": "com.normal", "m1": "com.msg"]
        let rendered = store.reconciled(current: ["n1", "m1"], appKeyOf: keys)
        store.sync(current: ["n1", "m1"], appKeyOf: keys)
        XCTAssertEqual(rendered, ["n1", "m1"])
        XCTAssertEqual(store.liveOrder, rendered)
    }

    func testNewWindowWithinGraceInheritsRankOnReconcile() {
        let timeBox = TimeBox(Date())
        let store = makeStore(timeBox: timeBox)
        let keys = ["n1": "com.normal", "m1": "com.msg"]
        store.sync(current: ["n1", "m1"], appKeyOf: keys)
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
        store.reorder(draggedID: "m1", relativeTo: "n1", after: true, current: ["m1", "n1"])
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
        timeBox.time = timeBox.time.addingTimeInterval(1)
        store.sync(current: ["n1"], appKeyOf: ["n1": "com.normal"])
        XCTAssertEqual(store.liveOrder, ["n1", "m1"])
        timeBox.time = timeBox.time.addingTimeInterval(1)
        let newKeys = ["n1": "com.normal", "m2": "com.msg"]
        let firstFrame = store.reconciled(current: ["n1", "m2"], appKeyOf: newKeys)
        XCTAssertEqual(firstFrame, ["n1", "m2"])
        store.sync(current: ["n1", "m2"], appKeyOf: newKeys)
        let postSync = store.reconciled(current: ["n1", "m2"], appKeyOf: newKeys)
        XCTAssertEqual(firstFrame, postSync)
    }

    func testGroupingKeepsFirstAppAppearanceAndExistingWindowOrder() {
        let keys = ["a1": "a", "a2": "a", "b1": "b", "b2": "b", "c1": "c"]
        XCTAssertEqual(
            StripOrdering.groupingByApp(["a1", "b2", "a2", "c1", "b1"], appKeyOf: keys),
            ["a1", "a2", "b2", "b1", "c1"]
        )
    }

    func testGroupingTreatsUnknownAppKeysAsSeparateWindows() {
        let keys = ["a1": "a", "a2": "a"]
        let grouped = StripOrdering.groupingByApp(["unknown1", "a1", "unknown2", "a2"], appKeyOf: keys)
        XCTAssertEqual(grouped, ["unknown1", "a1", "a2", "unknown2"])
        XCTAssertEqual(
            StripOrdering.reorderingGrouped(
                grouped,
                move: "unknown2",
                relativeTo: "unknown1",
                after: false,
                appKeyOf: keys
            ),
            ["unknown2", "unknown1", "a1", "a2"]
        )
    }

    func testGroupedDragMovesWholeAppAcrossAppsAndOneWindowWithinApp() {
        let order = ["a1", "a2", "b1", "b2", "c1"]
        let keys = ["a1": "a", "a2": "a", "b1": "b", "b2": "b", "c1": "c"]
        XCTAssertEqual(
            StripOrdering.reorderingGrouped(order, move: "a2", relativeTo: "b1", after: true, appKeyOf: keys),
            ["b1", "b2", "a1", "a2", "c1"]
        )
        XCTAssertEqual(
            StripOrdering.reorderingGrouped(order, move: "c1", relativeTo: "b2", after: false, appKeyOf: keys),
            ["a1", "a2", "c1", "b1", "b2"]
        )
        XCTAssertEqual(
            StripOrdering.reorderingGrouped(order, move: "a2", relativeTo: "a1", after: false, appKeyOf: keys),
            ["a2", "a1", "b1", "b2", "c1"]
        )
    }

    func testGroupedProjectionDoesNotWriteOrReplaceManualOrder() {
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2", "tabgrp-c1", "tabgrp-b2"]
        let keys = groupedAppKeys
        let defaults = groupedDefaults(manualOrder: manual)
        let store = StripOrderStore(
            defaults: defaults,
            stableKeptOrderProvider: { ["a", "b", "c"] },
            bootTimeProvider: { 100 }
        )
        let stableBefore = store.stableKeptAppOrder

        XCTAssertEqual(
            store.reconciled(current: manual, appKeyOf: keys, groupTasksByApp: true),
            ["tabgrp-a1", "tabgrp-a2", "tabgrp-b1", "tabgrp-b2", "tabgrp-c1"]
        )
        XCTAssertEqual(store.reconciled(current: manual, appKeyOf: keys), manual)
        XCTAssertEqual(store.liveOrder, manual)
        XCTAssertTrue(store.groupedLiveOrder.isEmpty)
        XCTAssertEqual(store.stableKeptAppOrder, stableBefore)
        XCTAssertEqual(defaults.stringArray(forKey: "stripLiveOrder"), manual)
        XCTAssertNil(defaults.object(forKey: "stripGroupedLiveOrder"))
    }

    func testGroupedDragsPreserveManualAndStableAppOrder() {
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2", "tabgrp-c1", "tabgrp-b2"]
        let defaults = groupedDefaults(manualOrder: manual)
        let store = StripOrderStore(
            defaults: defaults,
            stableKeptOrderProvider: { ["a", "b", "c"] },
            bootTimeProvider: { 100 }
        )
        let stableBefore = store.stableKeptAppOrder
        store.reorder(
            draggedID: "tabgrp-a2",
            relativeTo: "tabgrp-b1",
            after: true,
            current: manual,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )
        XCTAssertEqual(
            store.reconciled(current: manual, appKeyOf: groupedAppKeys, groupTasksByApp: true),
            ["tabgrp-b1", "tabgrp-b2", "tabgrp-a1", "tabgrp-a2", "tabgrp-c1"]
        )
        store.reorder(
            draggedID: "tabgrp-a2",
            relativeTo: "tabgrp-a1",
            after: false,
            current: manual,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )
        let grouped = ["tabgrp-b1", "tabgrp-b2", "tabgrp-a2", "tabgrp-a1", "tabgrp-c1"]
        XCTAssertEqual(store.groupedLiveOrder, grouped)
        XCTAssertEqual(store.reconciled(current: manual, appKeyOf: groupedAppKeys), manual)
        XCTAssertEqual(store.liveOrder, manual)
        XCTAssertEqual(store.stableKeptAppOrder, stableBefore)
        XCTAssertEqual(defaults.stringArray(forKey: "stripLiveOrder"), manual)
        XCTAssertEqual(defaults.stringArray(forKey: "stripKeptAppOrderV1"), stableBefore)
        XCTAssertEqual(defaults.stringArray(forKey: "stripGroupedLiveOrder"), grouped)
    }

    func testGroupedNoOpDropDoesNotCreateSeparateSavedOrder() {
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2"]
        let defaults = groupedDefaults(manualOrder: manual)
        let store = StripOrderStore(defaults: defaults, bootTimeProvider: { 100 })
        store.reorder(
            draggedID: "tabgrp-a2",
            relativeTo: "tabgrp-b1",
            after: false,
            current: manual,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )

        XCTAssertTrue(store.groupedLiveOrder.isEmpty)
        XCTAssertNil(defaults.object(forKey: "stripGroupedLiveOrder"))
        XCTAssertEqual(defaults.stringArray(forKey: "stripLiveOrder"), manual)
    }

    func testSameBootRelaunchRestoresGroupedAndManualOrdersIndependently() {
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2", "tabgrp-c1", "tabgrp-b2"]
        let defaults = groupedDefaults(manualOrder: manual)
        let store = StripOrderStore(defaults: defaults, bootTimeProvider: { 100 })
        store.reorder(
            draggedID: "tabgrp-c1",
            relativeTo: "tabgrp-a2",
            after: false,
            current: manual,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )
        let restored = StripOrderStore(defaults: defaults, bootTimeProvider: { 100 })

        XCTAssertEqual(
            restored.reconciled(current: manual, appKeyOf: groupedAppKeys, groupTasksByApp: true),
            ["tabgrp-c1", "tabgrp-a1", "tabgrp-a2", "tabgrp-b1", "tabgrp-b2"]
        )
        XCTAssertEqual(restored.reconciled(current: manual, appKeyOf: groupedAppKeys), manual)
    }

    func testNewBootCannotResurrectOldGroupedTokensAfterManualOrderIsSaved() {
        let defaults = groupedDefaults(manualOrder: ["tabgrp-a1", "tabgrp-b1"])
        defaults.set(["tabgrp-a1", "tabgrp-b1"], forKey: "stripGroupedLiveOrder")
        let newBoot = StripOrderStore(defaults: defaults, bootTimeProvider: { 101 })
        XCTAssertTrue(newBoot.groupedLiveOrder.isEmpty)
        XCTAssertNil(defaults.object(forKey: "stripGroupedLiveOrder"))
        let current = ["tabgrp-b1", "tabgrp-a1"]
        newBoot.sync(current: current, appKeyOf: groupedAppKeys)
        XCTAssertEqual(defaults.integer(forKey: "stripLiveOrderBootTime"), 101)

        let restored = StripOrderStore(defaults: defaults, bootTimeProvider: { 101 })
        XCTAssertTrue(restored.groupedLiveOrder.isEmpty)
        XCTAssertEqual(
            restored.reconciled(current: current, appKeyOf: groupedAppKeys, groupTasksByApp: true),
            current
        )
    }

    func testGroupedMoveCarriesBrieflyAbsentSiblingWhenItReturns() {
        let time = TimeBox(Date())
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2", "tabgrp-c1"]
        let defaults = groupedDefaults(manualOrder: manual)
        let store = StripOrderStore(defaults: defaults, now: { time.time }, bootTimeProvider: { 100 })
        store.sync(current: manual, appKeyOf: groupedAppKeys)
        store.reorder(
            draggedID: "tabgrp-c1",
            relativeTo: "tabgrp-a1",
            after: false,
            current: manual,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )
        time.time = time.time.addingTimeInterval(1)
        let whileAbsent = ["tabgrp-b1", "tabgrp-a2", "tabgrp-c1"]
        store.sync(current: whileAbsent, appKeyOf: groupedAppKeys)
        store.reorder(
            draggedID: "tabgrp-a2",
            relativeTo: "tabgrp-b1",
            after: true,
            current: whileAbsent,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )
        XCTAssertEqual(
            store.reconciled(current: whileAbsent, appKeyOf: groupedAppKeys, groupTasksByApp: true),
            ["tabgrp-c1", "tabgrp-b1", "tabgrp-a2"]
        )
        time.time = time.time.addingTimeInterval(1)
        store.sync(current: manual, appKeyOf: groupedAppKeys)
        XCTAssertEqual(
            store.reconciled(current: manual, appKeyOf: groupedAppKeys, groupTasksByApp: true),
            ["tabgrp-c1", "tabgrp-b1", "tabgrp-a1", "tabgrp-a2"]
        )
        XCTAssertEqual(store.reconciled(current: manual, appKeyOf: groupedAppKeys), manual)
    }

    func testGroupedMoveRetainsHiddenSiblingsFromTheGlobalInventory() {
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2", "tabgrp-c1", "tabgrp-b2"]
        let store = StripOrderStore(defaults: groupedDefaults(manualOrder: manual), bootTimeProvider: { 100 })
        let visibleOnDisplayAndDesktop: Set<String> = ["tabgrp-a1", "tabgrp-b1", "tabgrp-c1"]
        store.reorder(
            draggedID: "tabgrp-a1",
            relativeTo: "tabgrp-b1",
            after: true,
            current: manual,
            appKeyOf: groupedAppKeys,
            groupTasksByApp: true
        )
        let grouped = store.reconciled(current: manual, appKeyOf: groupedAppKeys, groupTasksByApp: true)
        XCTAssertEqual(grouped, ["tabgrp-b1", "tabgrp-b2", "tabgrp-a1", "tabgrp-a2", "tabgrp-c1"])
        XCTAssertEqual(grouped.filter(visibleOnDisplayAndDesktop.contains), ["tabgrp-b1", "tabgrp-a1", "tabgrp-c1"])
        XCTAssertEqual(Set(grouped), Set(manual))
        XCTAssertEqual(store.liveOrder, manual)
    }

    func testCombinedButtonsReadDraggedGroupOrderAndUncombinedButtonsRestoreManualOrder() {
        let manual = ["tabgrp-a1", "tabgrp-b1", "tabgrp-a2", "tabgrp-b2", "tabgrp-c1"]
        let store = StripOrderStore(defaults: groupedDefaults(manualOrder: manual), bootTimeProvider: { 100 })
        let keys = groupedAppKeys
        store.reorder(
            draggedID: "tabgrp-a1",
            relativeTo: "tabgrp-c1",
            after: true,
            current: manual,
            appKeyOf: keys,
            groupTasksByApp: true
        )
        let items = manual.map { id in
            StripItem(
                record: WindowRecord(
                    id: WindowID(rawValue: id),
                    appID: AppID(rawValue: keys[id]!),
                    pid: 42,
                    bundleIdentifier: keys[id],
                    title: id,
                    bounds: nil,
                    status: .inactive
                )
            )
        }
        for (mode, width, expected) in [
            (TaskbarCombineMode.always, CGFloat(1200), ["tabgrp-b1", "tabgrp-c1", "tabgrp-a1"]),
            (.whenFull, 400, ["tabgrp-b1", "tabgrp-c1", "tabgrp-a1"]),
            (.whenFull, 1200, manual),
            (.never, 400, manual),
        ] {
            let combines = StripButtons.shouldCombine(
                mode: mode,
                taskCount: items.count,
                taskAreaWidth: width,
                taskSlot: 171
            )
            let projection = StripProjection(
                snapshotItems: items,
                pinnedBundleIDs: [],
                displayFilter: .unfiltered,
                noWindowHome: [:],
                heldTitles: [:],
                frontWindowChipIDs: [],
                order: { store.reconciled(current: $0, appKeyOf: $1, groupTasksByApp: combines) },
                displayName: { $0 }
            )
            let buttons = StripButtons(projection: projection, mode: mode, taskAreaWidth: width, taskSlot: 171)
            XCTAssertEqual(buttons.tasks.map(\.id), expected)
            XCTAssertEqual(store.liveOrder, manual)
            if combines { XCTAssertEqual(buttons.membersByApp["a"]?.map(\.id), ["tabgrp-a1", "tabgrp-a2"]) }
        }
    }

    private var groupedAppKeys: [String: String] {
        ["tabgrp-a1": "a", "tabgrp-a2": "a", "tabgrp-b1": "b", "tabgrp-b2": "b", "tabgrp-c1": "c"]
    }

    private func groupedDefaults(manualOrder: [String]) -> UserDefaults {
        let suite = "test-grouped-task-order-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        defaults.set(manualOrder, forKey: "stripLiveOrder")
        defaults.set(100, forKey: "stripLiveOrderBootTime")
        return defaults
    }
}
