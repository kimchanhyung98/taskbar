import XCTest

@testable import Taskbar

@MainActor
final class AppMembershipControllerTests: XCTestCase {

    private var kept: KeptAppStore!
    private var drawer: DrawerStore!
    private var controller: AppMembershipController!

    private func makeDefaults() -> UserDefaults {
        let suite = "test-membership-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    override func setUp() {
        super.setUp()
        let defaults = makeDefaults()
        kept = KeptAppStore(defaults: defaults)
        drawer = DrawerStore(defaults: defaults) { [] }
        controller = AppMembershipController(
            keptAppStore: kept,
            drawerStore: drawer
        )
    }

    // MARK: - applyDragLanding（收纳落定补勾 kept；每次拖入都重新打开）

    func testApplyDragLandingEnablesKeptOnlyWhenEndedInDrawerFromStrip() {
        for source in [DragSource.strip, .drawer] {
            for endedInDrawer in [true, false] {
                let defaults = makeDefaults()
                let kept = KeptAppStore(defaults: defaults)
                let drawer = DrawerStore(defaults: defaults) { [] }
                let controller = AppMembershipController(
                    keptAppStore: kept,
                    drawerStore: drawer
                )
                if endedInDrawer { drawer.add("com.example.app") }
                controller.applyDragLanding(bundleID: "com.example.app", originSource: source)
                let expected = endedInDrawer && (source == .strip)
                XCTAssertEqual(
                    kept.contains("com.example.app"),
                    expected,
                    "source=\(source) endedInDrawer=\(endedInDrawer)"
                )
                XCTAssertEqual(drawer.contains("com.example.app"), endedInDrawer, "落定补勾不得改 drawer")
            }
        }
    }

    func testApplyDragLandingReEnablesKeptAfterManualUncheck() {
        drawer.add("com.example.app")
        controller.applyDragLanding(bundleID: "com.example.app", originSource: .strip)
        XCTAssertTrue(kept.contains("com.example.app"))
        controller.setKept("com.example.app", enabled: false)
        XCTAssertFalse(kept.contains("com.example.app"))
        controller.applyDragLanding(bundleID: "com.example.app", originSource: .strip)
        XCTAssertTrue(kept.contains("com.example.app"), "不是一次性播种：再次拖入重新打开")
    }

    // MARK: - setKept (kept只改 kept，可与 messaging 共存)

    func testSetKeptAddsWithoutChangingDrawerPlacement() {
        drawer.add("com.example.app")
        controller.setKept("com.example.app", enabled: true)
        XCTAssertTrue(kept.contains("com.example.app"))
        XCTAssertTrue(drawer.contains("com.example.app"))
    }

    /// 2026-08-20 反转：访达也走统一的「在程序坞中保留」，默认已由播种勾上，可以取消再勾回。
    func testSetKeptAcceptsFinderBothWays() {
        let finder = FinderTaskbarPolicy.bundleID
        XCTAssertTrue(kept.contains(finder), "新建 store 应已把访达播种为已保留")
        controller.setKept(finder, enabled: false)
        XCTAssertFalse(kept.contains(finder))
        controller.setKept(finder, enabled: true)
        XCTAssertTrue(kept.contains(finder))
    }

    func testMoveToDrawerAcceptsFinder() {
        let finder = FinderTaskbarPolicy.bundleID
        controller.moveToDrawer(finder)
        XCTAssertTrue(drawer.contains(finder))
    }

    func testUnsetKeptLeavesDrawerPlacementUntouched() {
        controller.setKept("com.example.app", enabled: true)
        drawer.add("com.example.app")
        controller.setKept("com.example.app", enabled: false)
        XCTAssertFalse(kept.contains("com.example.app"))
        XCTAssertTrue(drawer.contains("com.example.app"))
    }

    func testMoveToDrawerPreservesKept() {
        controller.setKept("com.example.app", enabled: true)
        controller.moveToDrawer("com.example.app")
        XCTAssertTrue(kept.contains("com.example.app"))
        XCTAssertTrue(drawer.contains("com.example.app"))
    }

    func testKeepMenuRoundTripPreservesDrawerPlacement() throws {
        let bundleID = "com.example.app"
        drawer.add(bundleID)
        for enabled in [false, true] {
            let items = LauncherMembershipItem.items(
                bundleID: bundleID,
                isKept: enabled,
                controller: controller
            )
            XCTAssertEqual(items.count, 1)
            let item = try XCTUnwrap(items.first)
            XCTAssertEqual(item.label, String(localized: "Keep in Dock"))
            XCTAssertEqual(item.isChecked, enabled)
            item.action()
            XCTAssertEqual(kept.contains(bundleID), !enabled)
            XCTAssertTrue(drawer.contains(bundleID))
        }
    }

    // MARK: - DrawerStore migration

    func testDrawerStoreMigratesLaunchFavoriteKey() {
        let defaults = makeDefaults()
        defaults.set(["com.example.fav1", "com.example.fav2"], forKey: "launchFavoriteBundleIDs")
        defaults.set(["com.example.existing"], forKey: "drawerBundleIDs")
        let migrated = DrawerStore(defaults: defaults) { [] }
        XCTAssertTrue(migrated.contains("com.example.fav1"))
        XCTAssertTrue(migrated.contains("com.example.fav2"))
        XCTAssertTrue(migrated.contains("com.example.existing"))
        XCTAssertNil(defaults.stringArray(forKey: "launchFavoriteBundleIDs"))
    }
}
