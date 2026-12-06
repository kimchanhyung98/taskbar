import XCTest

final class DragConversionPlanTests: XCTestCase {

    // MARK: - drawerDragOutMode

    func testEmptyBundleIDRejects() {
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: "",
                isInSnapshot: true,
                hasRealWindow: true,
                isKept: true
            ),
            .reject
        )
    }

    /// 2026-08-20：访达可以进抽屉，也就可以像普通应用一样拖回任务条。
    func testFinderDragsOutLikeAnOrdinaryApp() {
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: FinderTaskbarPolicy.bundleID,
                isInSnapshot: true,
                hasRealWindow: true,
                isKept: true
            ),
            .unstash
        )
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: FinderTaskbarPolicy.bundleID,
                isInSnapshot: true,
                hasRealWindow: false,
                isKept: true
            ),
            .keepPlacement
        )
    }

    func testRealWindowUnstashes() {
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: "com.example.app",
                isInSnapshot: true,
                hasRealWindow: true,
                isKept: false
            ),
            .unstash
        )
    }

    func testKeptAppWithoutSnapshotUsesKeepPlacement() {
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: "com.example.app",
                isInSnapshot: false,
                hasRealWindow: false,
                isKept: true
            ),
            .keepPlacement
        )
    }

    func testRunningFallbackUsesKeepPlacementWithoutKept() {
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: "com.example.app",
                isInSnapshot: true,
                hasRealWindow: false,
                isKept: false
            ),
            .keepPlacement
        )
    }

    func testInactiveUncheckedPlacementRejects() {
        XCTAssertEqual(
            DragConversionPlan.drawerDragOutMode(
                bundleID: "com.example.app",
                isInSnapshot: false,
                hasRealWindow: false,
                isKept: false
            ),
            .reject
        )
    }

    // MARK: - endAction

    func testStripAndFolderNeverRouteHere() {
        XCTAssertEqual(
            DragConversionPlan.endAction(
                source: .strip,
                isConvertedToStrip: false,
                isOverDropZone: true
            ),
            .none
        )
        XCTAssertEqual(
            DragConversionPlan.endAction(
                source: .folder,
                isConvertedToStrip: false,
                isOverDropZone: true
            ),
            .none
        )
    }

    func testConvertedDrawerDragCommits() {
        XCTAssertEqual(
            DragConversionPlan.endAction(
                source: .drawer,
                isConvertedToStrip: true,
                isOverDropZone: true
            ),
            .commitDrawerToStrip
        )
        XCTAssertEqual(
            DragConversionPlan.endAction(
                source: .drawer,
                isConvertedToStrip: true,
                isOverDropZone: false
            ),
            .commitDrawerToStrip
        )
    }

    func testUnconvertedDrawerDropOnStripFallbackUnstashes() {
        XCTAssertEqual(
            DragConversionPlan.endAction(
                source: .drawer,
                isConvertedToStrip: false,
                isOverDropZone: true
            ),
            .fallbackUnstash
        )
    }

    func testUnconvertedDrawerDropOutsideDoesNothing() {
        XCTAssertEqual(
            DragConversionPlan.endAction(
                source: .drawer,
                isConvertedToStrip: false,
                isOverDropZone: false
            ),
            .none
        )
    }

    // MARK: - 拖入抽屉落定 → 自动打开 kept

    /// 从抽屉外（任务条 / 消息区）带进来才打开。
    func testDropFromOutsideIntoDrawerEnablesKept() {
        XCTAssertTrue(DragConversionPlan.enablesKeptOnDrop(originSource: .strip, endedInDrawer: true))
    }

    /// 起拖来源就是抽屉 = 它本来就在里面（抽屉内重排、转正撤回），不是「拖入」。
    func testDragStartingInDrawerNeverEnablesKept() {
        XCTAssertFalse(DragConversionPlan.enablesKeptOnDrop(originSource: .drawer, endedInDrawer: true))
    }

    /// 文件夹 chip 与收纳语义完全隔离，永不进这条路。
    func testFolderDragNeverEnablesKept() {
        XCTAssertFalse(DragConversionPlan.enablesKeptOnDrop(originSource: .folder, endedInDrawer: true))
    }

    /// 落定后不在抽屉里 → 一律不打开，不管从哪儿来（撤销、降级移出、转正进任务条都走这支）。
    func testNotEndingInDrawerNeverEnablesKept() {
        for source in [DragSource.strip, .drawer, .folder] {
            XCTAssertFalse(DragConversionPlan.enablesKeptOnDrop(originSource: source, endedInDrawer: false))
        }
    }
}
