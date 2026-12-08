import XCTest

@testable import Taskbar

@MainActor
final class DrawerOrderStoreTests: XCTestCase {

    /// 테스트마다 별도 도메인 사용, 성공·실패와 관계없이 종료 시 삭제.
    private func makeDefaults() -> UserDefaults {
        let suite = "test-drawer-order-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }

    func testMoveOperatesOnFullOrderAndKeepsHiddenMembersRelative() {
        let store = DrawerStore(defaults: makeDefaults()) { [] }
        for id in ["a", "hidden-1", "hidden-2", "b"] { store.add(id) }

        store.move("a", to: "b")

        XCTAssertEqual(store.bundleIDs, ["hidden-1", "hidden-2", "b", "a"])
    }

    func testLegacyOrderAndMembershipRemainConsistentAcrossEditsAndReload() {
        let defaults = makeDefaults()
        defaults.set(["a", "missing.app", "b"], forKey: "drawerBundleIDs")
        defaults.set(["b", "deleted", "a", "a"], forKey: "drawerDisplayOrder")
        let store = DrawerStore(defaults: defaults) { nil }
        XCTAssertEqual(store.bundleIDs, ["b", "a", "missing.app"])

        store.remove("a")
        store.add("a")
        store.move("missing.app", to: "b")
        store.move("unknown", to: "b")
        store.move("b", to: "unknown")
        XCTAssertEqual(store.bundleIDs, ["missing.app", "b", "a"])
        XCTAssertEqual(DrawerStore(defaults: defaults) { nil }.bundleIDs, store.bundleIDs)
        XCTAssertEqual(defaults.stringArray(forKey: "drawerDisplayOrder"), store.bundleIDs)
    }
}
