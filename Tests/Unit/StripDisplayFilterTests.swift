import XCTest

final class StripDisplayFilterTests: XCTestCase {
    private let onA = StripDisplayFilter(scope: "A", connectedUUIDs: ["A", "B"], primaryUUID: "A")
    private let onB = StripDisplayFilter(scope: "B", connectedUUIDs: ["A", "B"], primaryUUID: "A")

    func testMainAndOwningScopeMirrorsOnPrimaryAndFiltersOtherBars() {
        let ids: Set<String> = ["A", "B", "C"]
        func filter(_ bar: String?, primary: String?, scope: TaskbarDisplayButtonScope) -> StripDisplayFilter {
            .forTaskbar(on: bar, buttonScope: scope, connectedUUIDs: ids, primaryUUID: primary)
        }
        XCTAssertEqual(filter("B", primary: "B", scope: .mainAndOwningDisplay), .unfiltered)
        XCTAssertEqual(filter("A", primary: nil, scope: .mainAndOwningDisplay), .unfiltered)
        XCTAssertEqual(filter(nil, primary: "A", scope: .owningDisplay), .unfiltered)
        for bar in ids {
            XCTAssertEqual(filter(bar, primary: "A", scope: .allDisplays), .unfiltered)
            let own = filter(bar, primary: "A", scope: .owningDisplay)
            let hybrid = filter(bar, primary: "A", scope: .mainAndOwningDisplay)
            for owner in ids {
                XCTAssertEqual(own.shows(.window(displayUUID: owner)), bar == owner)
                XCTAssertEqual(hybrid.shows(.window(displayUUID: owner)), bar == "A" || bar == owner)
                XCTAssertEqual(hybrid.shows(.runningWithoutWindow(displayUUID: owner)), bar == "A" || bar == owner)
            }
            XCTAssertTrue(hybrid.shows(.launcher))
        }
    }

    func testLaunchersShowEverywhere() {
        XCTAssertTrue(onA.shows(.launcher))
        XCTAssertTrue(onB.shows(.launcher))
        XCTAssertTrue(StripDisplayFilter.unfiltered.shows(.launcher))
    }

    func testNilScopeShowsEverything() {
        let filter = StripDisplayFilter(scope: nil, connectedUUIDs: ["A", "B"], primaryUUID: "A")
        XCTAssertTrue(filter.shows(.window(displayUUID: "B")))
        XCTAssertTrue(filter.shows(.window(displayUUID: nil)))
        XCTAssertTrue(filter.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertTrue(StripDisplayFilter.unfiltered.shows(.window(displayUUID: "Z")))
    }

    func testWindowShowsOnlyOnItsOwnDisplay() {
        XCTAssertTrue(onA.shows(.window(displayUUID: "A")))
        XCTAssertFalse(onB.shows(.window(displayUUID: "A")))
        XCTAssertTrue(onB.shows(.window(displayUUID: "B")))
        XCTAssertFalse(onA.shows(.window(displayUUID: "B")))
    }

    /// 실행 중이지만 창이 없으면 마지막 화면에만 표시하고, 위치가 없으면 주 화면에 표시.
    func testRunningWithoutWindowShowsOnItsHomeElsePrimary() {
        XCTAssertTrue(onA.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertFalse(onB.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertFalse(onA.shows(.runningWithoutWindow(displayUUID: "B")))
        XCTAssertTrue(onB.shows(.runningWithoutWindow(displayUUID: "B")))
        XCTAssertTrue(onA.shows(.runningWithoutWindow(displayUUID: "GONE")))
    }

    /// 창 위치를 알 수 없으면 메뉴 막대가 있는 주 화면에만 표시.
    func testUnknownDisplayFallsToPrimary() {
        XCTAssertTrue(onA.shows(.window(displayUUID: nil)))
        XCTAssertFalse(onB.shows(.window(displayUUID: nil)))
    }

    /// 연결이 끊긴 화면에 속한 창도 주 화면에 표시.
    func testDisconnectedDisplayFallsToPrimary() {
        XCTAssertTrue(onA.shows(.window(displayUUID: "GONE")))
        XCTAssertFalse(onB.shows(.window(displayUUID: "GONE")))
    }

    func testUnidentifiedPrimaryShowsUnknownItemsOnOneConnectedDisplay() {
        let connected: Set<String> = ["C", "B"]
        let onB = StripDisplayFilter(scope: "B", connectedUUIDs: connected, primaryUUID: nil)
        let onC = StripDisplayFilter(scope: "C", connectedUUIDs: connected, primaryUUID: nil)
        let unknownItems: [StripDisplayFilter.Subject] = [
            .window(displayUUID: nil), .window(displayUUID: "GONE"),
            .runningWithoutWindow(displayUUID: nil), .runningWithoutWindow(displayUUID: "GONE"),
        ]
        for item in unknownItems {
            XCTAssertTrue(onB.shows(item))
            XCTAssertFalse(onC.shows(item))
        }
        XCTAssertFalse(onB.shows(.window(displayUUID: "C")))
        XCTAssertTrue(onC.shows(.window(displayUUID: "C")))
    }

    func testEmptyDisplayTableHidesUnknownItemsOnAScopedStrip() {
        let filter = StripDisplayFilter(scope: "A", connectedUUIDs: [], primaryUUID: nil)
        XCTAssertFalse(filter.shows(.window(displayUUID: nil)))
        XCTAssertFalse(filter.shows(.window(displayUUID: "A")))
        XCTAssertFalse(filter.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertTrue(filter.shows(.launcher))
    }
}

final class TaskbarDesktopFilterTests: XCTestCase {
    private func window(
        _ group: String,
        _ cgID: CGWindowID?,
        display: String? = "A",
        status: WindowStatus = .inactive
    ) -> StripItem {
        StripItem(record: record(group, cgID, display: display, status: status))
    }

    private func record(_ group: String, _ cgID: CGWindowID?, display: String?, status: WindowStatus) -> WindowRecord {
        WindowRecord(
            id: WindowID(rawValue: cgID.map { "cgw-\($0)" } ?? group),
            appID: AppID(rawValue: "editor"),
            pid: 10,
            bundleIdentifier: "editor",
            title: group,
            bounds: nil,
            status: status,
            cgWindowID: cgID,
            groupID: group,
            displayUUID: display
        )
    }

    func testReturningFromAllDesktopsPreservesContinuouslySuspendedMembership() {
        for status in [WindowStatus.minimized, .hidden] {
            var filter = TaskbarDesktopFilter()
            _ = filter.hiddenWindowIDs(items: [window("editor", 3)], currentSpaceByDisplay: ["A": 11]) { _ in [11] }
            let items = [window("editor", 3, status: status)]
            filter.retainSuspendedMembership(items: items)
            filter.retainSuspendedMembership(items: items)
            XCTAssertEqual(
                filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["A": 12]) { _ in
                    XCTFail("The continuously suspended window already has a known Space")
                    return nil
                },
                ["editor"]
            )
        }
    }

    func testAllDesktopsForgetsGroupsThatReopenOrDisappearBeforeTheyAreSuspendedAgain() {
        let ordinary = window("editor", 3)
        let suspended = [window("editor", 3, status: .minimized)]
        for interim in [[ordinary], []] {
            var filter = TaskbarDesktopFilter()
            _ = filter.hiddenWindowIDs(items: [ordinary], currentSpaceByDisplay: ["A": 11]) { _ in [11] }
            filter.retainSuspendedMembership(items: interim)
            filter.retainSuspendedMembership(items: suspended)
            var reads = 0
            let hidden = filter.hiddenWindowIDs(items: suspended, currentSpaceByDisplay: ["A": 12]) { _ in
                reads += 1
                return nil
            }
            XCTAssertEqual(reads, 1)
            XCTAssertTrue(hidden.isEmpty)
        }
    }

    func testEachWindowUsesItsOwnDisplaysCurrentSpaceIncludingMultiSpaceWindows() {
        var filter = TaskbarDesktopFilter()
        let items = [
            window("editor", 1), window("other-space", 2), window("multi-space", 3),
            window("browser", 4, display: "B"),
        ]
        let memberships: [CGWindowID: [Int]] = [1: [11], 2: [21], 3: [11, 12], 4: [21]]
        let hidden = filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["A": 11, "B": 21]) { memberships[$0] }
        XCTAssertEqual(hidden, ["other-space"])

        let switched = filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["A": 12, "B": 21]) {
            memberships[$0]
        }
        XCTAssertEqual(switched, ["editor", "other-space"])
    }

    func testUnknownDisplayOrMembershipAndAppFallbackRemainVisible() {
        var filter = TaskbarDesktopFilter()
        let items = [
            window("missing-display", 1, display: nil), window("unread-display", 2, display: "B"),
            window("missing-membership", 3), window("empty-membership", 4),
            window("no-window-id", nil), window("app-editor", nil),
        ]
        let memberships: [CGWindowID: [Int]] = [1: [12], 2: [12], 4: []]
        let hidden = filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["A": 11]) { memberships[$0] }
        XCTAssertTrue(hidden.isEmpty)
    }

    func testUnreadMembershipOnAnOrdinaryWindowDoesNotKeepItHidden() {
        var filter = TaskbarDesktopFilter()
        let items = [window("group", 5)]
        let current = ["A": 11]
        XCTAssertEqual(filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: current) { _ in [12] }, ["group"])
        XCTAssertTrue(filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: current) { _ in [] }.isEmpty)
    }

    func testMinimizedAndHiddenGroupsKeepTheirLastSpaceAcrossDesktopAndTabChanges() {
        for status in [WindowStatus.minimized, .hidden] {
            var filter = TaskbarDesktopFilter()
            let original = [window("tab-group", 1)]
            XCTAssertTrue(
                filter.hiddenWindowIDs(items: original, currentSpaceByDisplay: ["A": 11]) { _ in [11] }.isEmpty
            )
            let suspended = [window("tab-group", 2, status: status)]
            XCTAssertEqual(
                filter.hiddenWindowIDs(items: suspended, currentSpaceByDisplay: ["A": 12]) { _ in [12] },
                ["tab-group"]
            )
            XCTAssertTrue(
                filter.hiddenWindowIDs(items: suspended, currentSpaceByDisplay: ["A": 11]) { _ in [] }.isEmpty
            )
            XCTAssertTrue(
                filter.hiddenWindowIDs(items: [window("tab-group", 2)], currentSpaceByDisplay: ["A": 12]) { _ in [12] }
                    .isEmpty
            )
        }
    }

    func testInitiallyMinimizedWindowSeedsMembershipAndPrunesItWhenWindowCloses() {
        var filter = TaskbarDesktopFilter()
        let items = [window("group", 5, status: .minimized)]
        let current = ["A": 11]
        XCTAssertEqual(filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: current) { _ in [12] }, ["group"])
        XCTAssertEqual(filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: current) { _ in nil }, ["group"])
        _ = filter.hiddenWindowIDs(items: [], currentSpaceByDisplay: current) { _ in nil }
        XCTAssertTrue(filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: current) { _ in nil }.isEmpty)
    }

    func testSuspendedWindowMovedBetweenDisplaysDoesNotReuseSourceSpace() {
        for status in [WindowStatus.minimized, .hidden] {
            var filter = TaskbarDesktopFilter()
            let current = ["A": 11, "B": 21]
            _ = filter.hiddenWindowIDs(items: [window("group", 5)], currentSpaceByDisplay: current) { _ in [11] }
            let moved = [window("group", 5, display: "B")]
            _ = filter.hiddenWindowIDs(items: moved, currentSpaceByDisplay: current) { _ in nil }

            let suspended = [window("group", 5, display: "B", status: status)]
            XCTAssertTrue(filter.hiddenWindowIDs(items: suspended, currentSpaceByDisplay: current) { _ in nil }.isEmpty)
            XCTAssertEqual(
                filter.hiddenWindowIDs(items: suspended, currentSpaceByDisplay: current) { _ in [22] },
                ["group"]
            )
            XCTAssertTrue(
                filter.hiddenWindowIDs(items: suspended, currentSpaceByDisplay: ["A": 11, "B": 22]) { _ in nil }.isEmpty
            )
        }
    }

    func testSuspendedWindowsFollowTheDropDesktopWithAndWithoutPriorMembership() {
        for status in [WindowStatus.minimized, .hidden] {
            for hasPriorMembership in [true, false] {
                var filter = TaskbarDesktopFilter()
                if hasPriorMembership {
                    _ = filter.hiddenWindowIDs(items: [window("group", 5)], currentSpaceByDisplay: ["A": 11]) { _ in
                        [11]
                    }
                }
                var moves = SuspendedWindowDesktopMoves()
                moves.record(groupID: "group", displayUUID: "B", spaceID: 21)
                let moved = record("group", 5, display: "B", status: status)
                moves.reconcile(with: DockSnapshot(windows: [moved.id: moved], orderedWindowIDs: [moved.id]))
                let items = [StripItem(record: moved)]
                XCTAssertTrue(
                    filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["A": 11, "B": 21], moves: moves) { _ in
                        [11]
                    }.isEmpty
                )
                XCTAssertEqual(
                    filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["A": 11, "B": 22], moves: moves) { _ in
                        [11]
                    },
                    ["group"]
                )
            }
        }
    }

    func testUnknownDropDesktopKeepsSuspendedWindowVisibleDespiteOldMembership() {
        var filter = TaskbarDesktopFilter()
        _ = filter.hiddenWindowIDs(items: [window("group", 5)], currentSpaceByDisplay: ["A": 11]) { _ in [11] }
        var moves = SuspendedWindowDesktopMoves()
        moves.record(groupID: "group", displayUUID: "B", spaceID: nil)
        let items = [window("group", 5, display: "B", status: .minimized)]
        let hidden = filter.hiddenWindowIDs(items: items, currentSpaceByDisplay: ["B": 21], moves: moves) { _ in [11] }
        XCTAssertTrue(hidden.isEmpty)
    }

    func testRestoringAWindowEndsTheDropDesktopOverrideForLaterMinimizations() {
        var filter = TaskbarDesktopFilter()
        var moves = SuspendedWindowDesktopMoves()
        moves.record(groupID: "group", displayUUID: "B", spaceID: 21)
        let restored = record("group", 5, display: "B", status: .active)
        moves.reconcile(with: DockSnapshot(windows: [restored.id: restored], orderedWindowIDs: [restored.id]))
        let visible = [StripItem(record: restored)]
        XCTAssertEqual(
            filter.hiddenWindowIDs(items: visible, currentSpaceByDisplay: ["B": 21], moves: moves) { _ in [22] },
            ["group"]
        )
        let minimized = [window("group", 5, display: "B", status: .minimized)]
        XCTAssertTrue(
            filter.hiddenWindowIDs(items: minimized, currentSpaceByDisplay: ["B": 22], moves: moves) { _ in nil }
                .isEmpty
        )
    }

    func testVisibleRepresentativeTabClearsTheDropDesktopDespiteAMinimizedSibling() {
        let backgroundTab = record("tab-group", 5, display: "B", status: .minimized)
        let representative = record("tab-group", 6, display: "B", status: .inactive)
        let snapshot = DockSnapshot(
            windows: [backgroundTab.id: backgroundTab, representative.id: representative],
            orderedWindowIDs: [backgroundTab.id, representative.id]
        )
        var moves = SuspendedWindowDesktopMoves()
        moves.record(groupID: "tab-group", displayUUID: "B", spaceID: 21)
        moves.reconcile(with: snapshot)

        var filter = TaskbarDesktopFilter()
        let visible = StripItem.items(from: snapshot)
        XCTAssertEqual(visible.map(\.cgWindowID), [6])
        _ = filter.hiddenWindowIDs(items: visible, currentSpaceByDisplay: ["B": 22], moves: moves) { _ in [22] }
        let minimized = [window("tab-group", 6, display: "B", status: .minimized)]
        XCTAssertTrue(
            filter.hiddenWindowIDs(items: minimized, currentSpaceByDisplay: ["B": 22], moves: moves) { _ in nil }
                .isEmpty
        )
    }
}
