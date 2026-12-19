import XCTest

final class StripProjectionTests: XCTestCase {
    func testCenteredStripLimitsTheGroupToItsButtonsAndMakesRoomOnNarrowScreens() {
        func widths(_ alignment: TaskbarAlignment, width: CGFloat, pins: Int, tasks: Int) -> StripAreaWidths {
            StripAreaWidths(
                alignment: alignment,
                overflowMode: alignment == .center ? .menu : .scroll,
                barWidth: width,
                barHeight: 40,
                pinnedCount: pins,
                taskCount: tasks,
                taskSlot: 48
            )
        }
        let centered = widths(.center, width: 1000, pins: 2, tasks: 3)
        XCTAssertEqual(centered.pinned, 80)
        XCTAssertEqual(centered.tasks, 144)
        XCTAssertEqual(centered.sideMargin, 368)
        let leading = widths(.left, width: 1000, pins: 2, tasks: 3)
        XCTAssertEqual(leading.tasks, 880)
        XCTAssertEqual(leading.sideMargin, 0)
        let crowded = widths(.center, width: 120, pins: 6, tasks: 3)
        XCTAssertEqual(crowded.pinned, 40)
        XCTAssertEqual(crowded.tasks, 40)
        XCTAssertEqual(crowded.sideMargin, 0)
        let empty = widths(.center, width: 120, pins: 0, tasks: 0)
        XCTAssertEqual(empty.tasks, 0)
        XCTAssertEqual(empty.pinned, 0)
        XCTAssertEqual(empty.sideMargin, 40)
    }

    func testManyPinsLeaveRoomForAWindowBesideTheOverflowButton() {
        for alignment in TaskbarAlignment.allCases {
            func taskArea(_ mode: TaskbarOverflowMode, count: Int) -> CGFloat {
                StripAreaWidths(
                    alignment: alignment,
                    overflowMode: mode,
                    barWidth: 840,
                    barHeight: 40,
                    pinnedCount: 20,
                    taskCount: count,
                    taskSlot: 48
                ).tasks
            }
            let menu = StripOverflowLayout(
                itemCount: 3,
                availableWidth: taskArea(.menu, count: 3),
                itemWidth: 48,
                menuWidth: 40
            )
            XCTAssertEqual(menu.visibleCount, 1)
            XCTAssertEqual(menu.hiddenCount, 2)
            XCTAssertEqual(taskArea(.scroll, count: 3), 48)
            XCTAssertEqual(taskArea(.menu, count: 1), 48)
        }
    }

    func testOverflowMenuIsAbsentWhenAllCardsFitExactly() {
        let layout = StripOverflowLayout(itemCount: 3, availableWidth: 513, itemWidth: 171, menuWidth: 30)
        XCTAssertEqual(layout.visibleCount, 3)
        XCTAssertEqual(layout.hiddenCount, 0)
    }

    func testOverflowMenuReservesItsOwnWidthBeforeChoosingWholeCards() {
        let layout = StripOverflowLayout(itemCount: 3, availableWidth: 512, itemWidth: 171, menuWidth: 30)
        XCTAssertEqual(layout.visibleCount, 2)
        XCTAssertEqual(layout.hiddenCount, 1)
        let menuNeedsAnotherCard = StripOverflowLayout(
            itemCount: 3,
            availableWidth: 350,
            itemWidth: 171,
            menuWidth: 30
        )
        XCTAssertEqual(menuNeedsAnotherCard.visibleCount, 1)
        XCTAssertEqual(menuNeedsAnotherCard.hiddenCount, 2)
    }

    func testOverflowMenuWorksWhenNoWholeCardFitsAndWithHiddenTitles() {
        let narrow = StripOverflowLayout(itemCount: 4, availableWidth: 100, itemWidth: 171, menuWidth: 30)
        XCTAssertEqual(narrow.visibleCount, 0)
        XCTAssertEqual(narrow.hiddenCount, 4)
        let icons = StripOverflowLayout(itemCount: 4, availableWidth: 138, itemWidth: 36, menuWidth: 30)
        XCTAssertEqual(icons.visibleCount, 3)
        XCTAssertEqual(icons.hiddenCount, 1)
    }

    func testOverflowMenuRecomputesWithoutLosingTasksAcrossWidthAndScaleChanges() {
        for scale: CGFloat in [0.8, 1, 1.6] {
            for width: CGFloat in [0, 24, 30, 100, 342, 372, 684, 1500] {
                let cardWidth: CGFloat = 36 * scale
                let menuWidth: CGFloat = 30 * scale
                let layout = StripOverflowLayout(
                    itemCount: 12,
                    availableWidth: width,
                    itemWidth: cardWidth,
                    menuWidth: menuWidth
                )
                XCTAssertEqual(layout.visibleCount + layout.hiddenCount, 12)
                XCTAssertGreaterThanOrEqual(layout.visibleCount, 0)
                let occupied =
                    CGFloat(layout.visibleCount) * cardWidth + (layout.hiddenCount > 0 ? min(width, menuWidth) : 0)
                XCTAssertLessThanOrEqual(occupied, width)
            }
        }
    }

    func testEmptyOverflowLayoutAndInvalidGeometryRemainBounded() {
        let empty = StripOverflowLayout(itemCount: 0, availableWidth: 0, itemWidth: 171, menuWidth: 30)
        XCTAssertEqual(empty.visibleCount, 0)
        XCTAssertEqual(empty.hiddenCount, 0)
        for width: CGFloat in [-1, .nan, .infinity] {
            let layout = StripOverflowLayout(itemCount: 3, availableWidth: width, itemWidth: 171, menuWidth: 30)
            XCTAssertEqual(layout.visibleCount, 0)
            XCTAssertEqual(layout.hiddenCount, 3)
        }
    }

    private func item(_ id: String, app: String, title: String = "", display: String? = nil) -> StripItem {
        StripItem(
            record: WindowRecord(
                id: WindowID(rawValue: id),
                appID: AppID(rawValue: app),
                pid: 10,
                bundleIdentifier: app,
                title: title,
                bounds: nil,
                status: .inactive,
                displayUUID: display
            )
        )
    }

    private func project(
        _ snapshot: [StripItem],
        pins: [String],
        display: StripDisplayFilter = .unfiltered,
        hiddenDesktopWindowIDs: Set<String> = [],
        home: [String: String] = [:],
        reverse: Bool = false,
        groupTasksByApp: Bool = false
    ) -> StripProjection {
        StripProjection(
            snapshotItems: snapshot,
            pinnedBundleIDs: pins,
            displayFilter: display,
            hiddenDesktopWindowIDs: hiddenDesktopWindowIDs,
            noWindowHome: home,
            heldTitles: [:],
            frontWindowChipIDs: [],
            order: { ids, appKeyOf in
                let ordered = reverse ? Array(ids.reversed()) : ids
                return groupTasksByApp ? StripOrdering.groupingByApp(ordered, appKeyOf: appKeyOf) : ordered
            },
            displayName: { $0.capitalized }
        )
    }

    func testAllPinnedIconsSurviveAppExitWhileEveryRunningWindowHasItsOwnTask() {
        let pins = ["quit", "chat", "waiting"]
        let items = [item("main", app: "chat"), item("popout", app: "chat"), item("app-waiting", app: "waiting")]
        let live = project(items, pins: pins, reverse: true)
        XCTAssertEqual(live.pinnedBundleIDs, pins)
        XCTAssertEqual(live.tasks.map(\.id), ["app-waiting", "popout", "main"])
        XCTAssertEqual(live.labelTitleByChipID["app-waiting"], "Waiting")
        XCTAssertTrue(live.badgeEntryIDByBundle.isEmpty)
        let afterQuit = project([], pins: pins)
        XCTAssertEqual(afterQuit.pinnedBundleIDs, pins)
        XCTAssertTrue(afterQuit.tasks.isEmpty)
    }

    func testPinnedLaunchFeedbackEndsWithTheLaunchEvenWhenOnlyAWindowlessAppRemains() {
        let id = "editor"
        let fallback = item("app-editor", app: id)
        let projection = project([fallback, item("other", app: "browser")], pins: [id])
        for mode in TaskbarCombineMode.allCases {
            let buttons = StripButtons(projection: projection, mode: mode, taskAreaWidth: 20, taskSlot: 40)
            XCTAssertTrue(buttons.showsPinnedLaunchFeedback(id, launchingBundleIDs: [id]))
            XCTAssertFalse(buttons.showsPinnedLaunchFeedback(id, launchingBundleIDs: []))
            XCTAssertFalse(buttons.showsPinnedLaunchFeedback(id, launchingBundleIDs: ["other"]))
        }
    }

    func testWindowlessTaskShowsLaunchFeedbackWithOrWithoutASeparatePin() {
        let id = "editor"
        let fallback = item("app-editor", app: id)
        let window = item("cg-1", app: "browser")
        for pins in [[], [id]] {
            let projection = project([fallback, window], pins: pins)
            for mode in TaskbarCombineMode.allCases {
                let buttons = StripButtons(projection: projection, mode: mode, taskAreaWidth: 600, taskSlot: 40)
                XCTAssertEqual(buttons.tasks.contains { $0.id == fallback.id }, pins.isEmpty || !buttons.combines)
                XCTAssertTrue(buttons.showsTaskLaunchFeedback(fallback, launchingBundleIDs: [id]))
                XCTAssertFalse(buttons.showsTaskLaunchFeedback(fallback, launchingBundleIDs: []))
                XCTAssertFalse(buttons.showsTaskLaunchFeedback(fallback, launchingBundleIDs: ["browser"]))
                XCTAssertFalse(buttons.showsTaskLaunchFeedback(window, launchingBundleIDs: ["browser"]))
            }
        }
    }

    func testExistingWindowsKeepTheirButtonsWithoutPinnedLaunchFeedbackInEveryCombineMode() {
        let id = "editor"
        let first = item("one", app: id)
        for windows in [[first], [first, item("two", app: id)]] {
            let projection = project(windows, pins: [id])
            for mode in TaskbarCombineMode.allCases {
                for width: CGFloat in [20, 500] {
                    let buttons = StripButtons(projection: projection, mode: mode, taskAreaWidth: width, taskSlot: 40)
                    XCTAssertFalse(buttons.showsPinnedLaunchFeedback(id, launchingBundleIDs: [id]), "\(mode), \(width)")
                    let entries = buttons.combines ? buttons.members(of: first) : buttons.tasks
                    XCTAssertEqual(entries.map(\.id), windows.map(\.id))
                }
            }
        }
    }

    func testEachDisplayKeepsAllPinsAndUsesTheSameGlobalTaskOrder() {
        let items = [
            item("a", app: "editor", display: "A"), item("b", app: "editor", display: "B"),
            item("app-browser", app: "browser"),
        ]
        let pins = ["editor", "offline"]
        let filter = StripDisplayFilter(scope: "B", connectedUUIDs: ["A", "B"], primaryUUID: "A")
        let p = project(items, pins: pins, display: filter, home: ["browser": "B"], reverse: true)
        XCTAssertEqual(p.pinnedBundleIDs, pins)
        XCTAssertEqual(p.tasks.map(\.id), ["app-browser", "b"])
        XCTAssertEqual(p.liveOrderIDs, ["a", "b", "app-browser"])
        XCTAssertEqual(p.otherDisplayIDs, ["a"])
    }

    func testRemovingPinMovesBadgeToFirstVisibleTaskWithoutChangingTaskOrder() {
        let items = [item("one", app: "chat"), item("two", app: "chat")]
        let unpinned = project(items, pins: [], reverse: true)
        XCTAssertEqual(unpinned.tasks, project(items, pins: ["chat"], reverse: true).tasks)
        XCTAssertEqual(unpinned.badgeEntryIDByBundle, ["chat": "two"])
    }

    func testCurrentDesktopKeepsPinsAndWindowlessAppsWhilePreservingSharedOrder() {
        let items = [
            item("elsewhere", app: "editor", display: "A"),
            item("current", app: "editor", display: "A"),
            item("second-screen", app: "chat", display: "B"),
            item("app-browser", app: "browser", display: "A"),
        ]
        let display = StripDisplayFilter(scope: "A", connectedUUIDs: ["A", "B"], primaryUUID: "A")
        let pins = ["editor", "offline"]
        let all = project(items, pins: pins, display: display, reverse: true)
        let current = project(
            items,
            pins: pins,
            display: display,
            hiddenDesktopWindowIDs: ["elsewhere", "second-screen", "app-browser"],
            reverse: true
        )
        XCTAssertEqual(all.tasks.map(\.id), ["app-browser", "current", "elsewhere"])
        XCTAssertEqual(current.tasks.map(\.id), ["app-browser", "current"])
        XCTAssertEqual(current.pinnedBundleIDs, pins)
        XCTAssertEqual(current.liveOrderIDs, items.map(\.id))
        XCTAssertEqual(current.appKeyByChipID, all.appKeyByChipID)
        XCTAssertEqual(current.otherDisplayIDs, ["second-screen"])
        XCTAssertEqual(current.otherDesktopIDs, ["elsewhere"])
    }

    func testUnpinnedFinderHidesOnlyItsWindowlessTask() {
        let id = FinderTaskbarPolicy.bundleID
        XCTAssertTrue(project([item("app-" + id, app: id)], pins: []).tasks.isEmpty)
        XCTAssertEqual(project([item("real", app: id)], pins: []).tasks.map(\.id), ["real"])
    }

    func testPinnedFinderWithoutWindowsKeepsOnlyItsLauncher() {
        let id = FinderTaskbarPolicy.bundleID
        let projection = project([item("app-" + id, app: id)], pins: [id])

        XCTAssertEqual(projection.pinnedBundleIDs, [id])
        XCTAssertTrue(projection.tasks.isEmpty)
        XCTAssertTrue(projection.liveOrderIDs.isEmpty)
        for mode in [TaskbarCombineMode.never, .always, .whenFull] {
            let buttons = StripButtons(projection: projection, mode: mode, taskAreaWidth: 0, taskSlot: 48)
            XCTAssertTrue(buttons.tasks.isEmpty)
            XCTAssertNil(buttons.membersByApp[id])
        }
    }

    func testPinnedFinderKeepsRealWindowsAndOtherWindowlessApps() {
        let id = FinderTaskbarPolicy.bundleID
        let projection = project(
            [
                item("app-" + id, app: id), item("documents", app: id), item("downloads", app: id),
                item("app-music", app: "music"),
            ],
            pins: [id]
        )

        XCTAssertEqual(projection.pinnedBundleIDs, [id])
        XCTAssertEqual(projection.tasks.map(\.id), ["documents", "downloads", "app-music"])
    }

    func testAppGroupingKeepsEveryWindowAndPreservesInventoryAndPinnedOrder() {
        let items = [
            item("a1", app: "editor"), item("b1", app: "browser"),
            item("a2", app: "editor"), item("b2", app: "browser"), item("c1", app: "chat"),
        ]
        let pins = ["chat", "editor"]
        let ungrouped = project(items, pins: pins)
        let grouped = project(items, pins: pins, groupTasksByApp: true)

        XCTAssertEqual(grouped.tasks.map(\.id), ["a1", "a2", "b1", "b2", "c1"])
        XCTAssertEqual(Set(grouped.tasks.map(\.id)), Set(ungrouped.tasks.map(\.id)))
        XCTAssertEqual(grouped.liveOrderIDs, ungrouped.liveOrderIDs)
        XCTAssertEqual(grouped.pinnedBundleIDs, pins)
        XCTAssertEqual(project(items, pins: pins).tasks, ungrouped.tasks)
    }

    func testCombiningAtCapacityUnifiesPinsAndRetainsOnlyLocalMembersInOrder() {
        let items = [
            item("p1", app: "pinned", display: "A"), item("u1", app: "editor", display: "A"),
            item("p2", app: "pinned", display: "B"), item("u2", app: "editor", display: "A"),
            item("p3", app: "pinned", display: "A"), item("other-screen", app: "editor", display: "B"),
            item("other-space", app: "editor", display: "A"),
            item("app-music", app: "music", display: "A"),
        ]
        let filter = StripDisplayFilter(scope: "A", connectedUUIDs: ["A", "B"], primaryUUID: "A")
        let projection = project(
            items,
            pins: ["pinned", "music", "offline"],
            display: filter,
            hiddenDesktopWindowIDs: ["other-space"]
        )
        let exact = StripButtons(projection: projection, mode: .whenFull, taskAreaWidth: 200, taskSlot: 40)
        XCTAssertFalse(exact.combines)
        XCTAssertEqual(exact.tasks.map(\.id), ["p1", "u1", "u2", "p3", "app-music"])
        let crowded = StripButtons(projection: projection, mode: .whenFull, taskAreaWidth: 199, taskSlot: 40)
        XCTAssertTrue(crowded.combines)
        XCTAssertEqual(crowded.tasks.map(\.id), ["u1"])
        XCTAssertEqual(crowded.members(of: crowded.tasks[0]).map(\.id), ["u1", "u2"])
        XCTAssertEqual(crowded.membersByApp["pinned"]?.map(\.id), ["p1", "p3"])
        XCTAssertEqual(crowded.membersByApp["music"]?.map(\.id), ["app-music"])
        XCTAssertNil(crowded.membersByApp["offline"])
        XCTAssertEqual(projection.liveOrderIDs, items.map(\.id))
        XCTAssertEqual(
            StripButtons(projection: projection, mode: .never, taskAreaWidth: 0, taskSlot: 40).tasks,
            exact.tasks
        )
        XCTAssertEqual(
            StripButtons(projection: projection, mode: .always, taskAreaWidth: 1000, taskSlot: 40).tasks,
            crowded.tasks
        )
    }

    func testAppGroupingPrecedesDisplayFilters() {
        let items = [
            item("a1", app: "editor", display: "A"), item("b1", app: "browser", display: "B"),
            item("a2", app: "editor", display: "B"), item("b2", app: "browser", display: "B"),
            item("c1", app: "chat", display: "B"),
        ]
        let filter = StripDisplayFilter(scope: "B", connectedUUIDs: ["A", "B"], primaryUUID: "A")
        let projection = project(
            items,
            pins: [],
            display: filter,
            groupTasksByApp: true
        )

        XCTAssertEqual(projection.tasks.map(\.id), ["a2", "b1", "b2", "c1"])
        XCTAssertEqual(projection.liveOrderIDs, items.map(\.id))
        XCTAssertEqual(projection.otherDisplayIDs, ["a1"])
    }

    func testAppGroupingPrecedesDisplayAndDesktopFilters() {
        let items = [
            item("a1", app: "editor", display: "A"), item("b1", app: "browser", display: "B"),
            item("a2", app: "editor", display: "B"), item("b2", app: "browser", display: "B"),
            item("c1", app: "chat", display: "B"),
        ]
        let filter = StripDisplayFilter(scope: "B", connectedUUIDs: ["A", "B"], primaryUUID: "A")
        let projection = project(
            items,
            pins: [],
            display: filter,
            hiddenDesktopWindowIDs: ["b2"],
            groupTasksByApp: true
        )

        XCTAssertEqual(projection.tasks.map(\.id), ["a2", "b1", "c1"])
        XCTAssertEqual(projection.liveOrderIDs, items.map(\.id))
        XCTAssertEqual(projection.otherDisplayIDs, ["a1"])
        XCTAssertEqual(projection.otherDesktopIDs, ["b2"])
    }
}
