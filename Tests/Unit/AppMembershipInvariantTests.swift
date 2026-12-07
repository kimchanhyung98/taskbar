import XCTest

@testable import Taskbar

/// 앱 보존·서랍 변경은 기존 설정 키를 보존하고 중복·빈 항목을 만들지 않음.
@MainActor
final class AppMembershipInvariantTests: XCTestCase {
    private static let liveKeys: Set<String> = [
        "keptAppBundleIDsV3", "keptAppFinderSeededV1",
        "drawerBundleIDs", "drawerDisplayOrder",
    ]
    private static let frozenSeed: [String: [String]] = [
        "keptAppBundleIDsV2": ["com.legacy.v2"],
        "keptAppBundleIDs": ["com.legacy.v1"],
        "pinnedAppBundleIDs": ["com.legacy.pinned"],
        "messagingBundleIDsV2": ["com.legacy.current"],
        "messagingOptOutBundleIDsV2": ["com.legacy.excluded"],
        "messagingBundleIDs": ["com.legacy.messaging"],
        "messagingOptOutBundleIDs": ["com.legacy.optout"],
    ]

    private var suite = ""
    private var defaults: UserDefaults!
    private var kept: KeptAppStore!
    private var drawer: DrawerStore!
    private var controller: AppMembershipController!

    override func setUp() {
        super.setUp()
        suite = "test-membership-invariants-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        for (key, value) in Self.frozenSeed { defaults.set(value, forKey: key) }
        kept = KeptAppStore(defaults: defaults)
        drawer = DrawerStore(defaults: defaults) { [] }
        controller = AppMembershipController(keptAppStore: kept, drawerStore: drawer)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    private func assertInvariants(_ step: String, file: StaticString = #filePath, line: UInt = #line) {
        for (name, list) in [
            ("kept", kept.bundleIDs), ("drawer", drawer.bundleIDs),
        ] {
            XCTAssertEqual(Set(list).count, list.count, "[\(step)] \(name) 有重复", file: file, line: line)
            XCTAssertFalse(
                list.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty },
                "[\(step)] \(name) 有空白",
                file: file,
                line: line
            )
        }
        let keys = Set(defaults.persistentDomain(forName: suite)?.keys.map { $0 } ?? [])
        let allowed = Self.liveKeys.union(Self.frozenSeed.keys)
        XCTAssertTrue(
            keys.isSubset(of: allowed),
            "[\(step)] 出现了未登记的键：\(keys.subtracting(allowed))",
            file: file,
            line: line
        )
        for (key, value) in Self.frozenSeed {
            XCTAssertEqual(defaults.stringArray(forKey: key), value, "[\(step)] 冻结旧键被改写：\(key)", file: file, line: line)
        }
    }

    func testEveryPublicMutationKeepsTheInvariants() {
        assertInvariants("init")
        controller.setKept("com.example.a", enabled: true)
        assertInvariants("setKept on")
        controller.setKept("  ", enabled: true)
        assertInvariants("setKept blank")
        controller.setKept("com.example.a", enabled: true)
        assertInvariants("setKept twice")
        controller.moveToDrawer("com.example.a")
        assertInvariants("moveToDrawer")
        controller.moveToDrawer("com.example.a")
        assertInvariants("moveToDrawer twice")
        controller.applyDragLanding(bundleID: "com.example.b", originSource: .strip)
        assertInvariants("landing not in drawer")
        drawer.add("com.example.b")
        controller.applyDragLanding(bundleID: "com.example.b", originSource: .strip)
        assertInvariants("landing in drawer")
        controller.setKept("com.example.a", enabled: false)
        assertInvariants("setKept off")
        drawer.remove("com.example.a")
        assertInvariants("drawer remove")
        XCTAssertTrue(kept.contains("com.example.b"))
    }

}
