import XCTest

@testable import Taskbar

@MainActor
final class KeptAppStoreTests: XCTestCase {

    /// 기본 fixture에서는 Finder 초기 고정을 생략해 설정 이전만 검증. 초기 고정은 별도 사례로 확인.
    private func makeDefaults(finderSeeded: Bool = true) -> UserDefaults {
        let suite = "test-kept-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.removePersistentDomain(forName: suite)
        if finderSeeded { defaults.set(true, forKey: KeptAppStore.finderSeedKey) }
        return defaults
    }

    func testFreshInstallPersistsEmptyV3MigrationMarker() {
        let defaults = makeDefaults()
        let store = KeptAppStore(defaults: defaults)
        XCTAssertTrue(store.bundleIDs.isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: KeptAppStore.defaultsKey), [])
    }

    func testPinnedSlotMenuCanLockOrderWithoutPreventingExplicitUnpin() throws {
        let defaults = makeDefaults()
        let store = KeptAppStore(defaults: defaults)
        let settings = AppSettingsStore(defaults: defaults)
        store.add("app")
        func menu() -> [LauncherMembershipItem] {
            LauncherMembershipItem.items(bundleID: "app", store: store, pinnedSlotSettings: settings)
        }
        XCTAssertEqual(menu().map(\.isChecked), [true, false])
        try XCTUnwrap(menu().last).action()
        XCTAssertTrue(settings.pinnedAppOrderLocked)
        XCTAssertEqual(menu().map(\.isChecked), [true, true])
        try XCTUnwrap(menu().first).action()
        XCTAssertTrue(store.bundleIDs.isEmpty)
        let task = LauncherMembershipItem.items(bundleID: "app", store: store, pinnedSlotSettings: nil)
        XCTAssertEqual(task.map(\.isChecked), [false])
        try XCTUnwrap(task.first).action()
        XCTAssertEqual(store.bundleIDs, ["app"])
        XCTAssertTrue(settings.pinnedAppOrderLocked)
    }

    // MARK: - Finder 최초 고정

    func testFreshInstallSeedsFinderAsKept() {
        let defaults = makeDefaults(finderSeeded: false)
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(store.bundleIDs, [FinderTaskbarPolicy.bundleID])
        XCTAssertEqual(
            defaults.stringArray(forKey: KeptAppStore.defaultsKey),
            [FinderTaskbarPolicy.bundleID]
        )
        XCTAssertTrue(defaults.bool(forKey: KeptAppStore.finderSeedKey))
    }

    func testExistingUserGetsFinderAppendedAtTail() {
        // V3 이전 여부와 독립된 키로 초기 고정을 판정하고 기존 순서 끝에 Finder 추가.
        let defaults = makeDefaults(finderSeeded: false)
        defaults.set(["com.example.first", "com.example.second"], forKey: KeptAppStore.defaultsKey)
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(
            store.bundleIDs,
            ["com.example.first", "com.example.second", FinderTaskbarPolicy.bundleID]
        )
    }

    func testUncheckedFinderIsNotReseededOnNextLaunch() {
        let defaults = makeDefaults(finderSeeded: false)
        let first = KeptAppStore(defaults: defaults)
        first.remove(FinderTaskbarPolicy.bundleID)  // 사용자가 고정 해제
        let second = KeptAppStore(defaults: defaults)  // 다음 실행에서 다시 로드
        XCTAssertFalse(second.contains(FinderTaskbarPolicy.bundleID))
    }

    // MARK: - 새 설치의 시스템 앱 실행기 고정

    func testFreshInstallKeepsAppsRightAfterFinder() {
        let store = KeptAppStore(defaults: makeDefaults(finderSeeded: false))
        store.seedSystemAppLauncherForFreshInstall(lineage: .pristine) { _ in true }
        XCTAssertEqual(store.bundleIDs, [FinderTaskbarPolicy.bundleID, "com.apple.apps.launcher"])
    }

    func testLaunchpadIsNeverSeededBeforeMacOS26() {
        let store = KeptAppStore(defaults: makeDefaults())
        store.seedSystemAppLauncherForFreshInstall(lineage: .pristine) { $0 == "com.apple.launchpad.launcher" }
        XCTAssertTrue(store.bundleIDs.isEmpty)
    }

    func testUpgraderNeverGetsSystemAppLauncher() {
        let defaults = makeDefaults()
        defaults.set(["com.example.app"], forKey: KeptAppStore.defaultsKey)
        let store = KeptAppStore(defaults: defaults)
        store.seedSystemAppLauncherForFreshInstall(lineage: .priorUse) { _ in true }
        XCTAssertEqual(store.bundleIDs, ["com.example.app"])
    }

    func testNoInstalledLauncherSeedsNothing() {
        let store = KeptAppStore(defaults: makeDefaults())
        store.seedSystemAppLauncherForFreshInstall(lineage: .pristine) { _ in false }
        XCTAssertTrue(store.bundleIDs.isEmpty)
    }

    func testLoadsFromV3Key() {
        let defaults = makeDefaults()
        defaults.set(["com.example.app"], forKey: KeptAppStore.defaultsKey)
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(store.bundleIDs, ["com.example.app"])
    }

    func testCanKeepAcceptsFinderAndRejectsBlank() {
        let store = KeptAppStore(defaults: makeDefaults())
        XCTAssertTrue(store.canKeep(FinderTaskbarPolicy.bundleID))
        XCTAssertFalse(store.canKeep("   "))
    }

    func testAddAcceptsFinder() {
        let defaults = makeDefaults()
        let store = KeptAppStore(defaults: defaults)
        store.add(FinderTaskbarPolicy.bundleID)
        XCTAssertEqual(store.bundleIDs, [FinderTaskbarPolicy.bundleID])
    }

    func testAddAndContains() {
        let defaults = makeDefaults()
        let store = KeptAppStore(defaults: defaults)
        store.add("com.example.app")
        XCTAssertTrue(store.contains("com.example.app"))
        XCTAssertEqual(defaults.stringArray(forKey: KeptAppStore.defaultsKey), ["com.example.app"])
    }

    func testRemove() {
        let defaults = makeDefaults()
        defaults.set(["com.example.first", "com.example.second"], forKey: KeptAppStore.defaultsKey)
        let store = KeptAppStore(defaults: defaults)
        store.remove("com.example.first")
        XCTAssertFalse(store.contains("com.example.first"))
        XCTAssertEqual(defaults.stringArray(forKey: KeptAppStore.defaultsKey), ["com.example.second"])
    }

    // MARK: - V3 저장 형식으로 이전

    func testMigratesFromV2PlusMessaging() {
        let defaults = makeDefaults()
        defaults.set(["com.example.kept"], forKey: KeptAppStore.previousDefaultsKey)  // kept V2
        defaults.set(["com.chat.app"], forKey: "messagingBundleIDsV2")  // 우선하는 메시지 앱 목록
        defaults.set(["com.ignored.pinned"], forKey: "pinnedAppBundleIDs")  // V2가 있으면 이전 고정·서랍 키 제외
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(store.bundleIDs, ["com.example.kept", "com.chat.app"])
        XCTAssertEqual(
            defaults.stringArray(forKey: KeptAppStore.defaultsKey),
            ["com.example.kept", "com.chat.app"]
        )
    }

    func testMessagingV2KeyIsAuthoritativeEvenWhenEmpty() {
        // 메시지 V2가 빈 배열이면 이전 메시지 키로 되돌아가 합치지 않음.
        let defaults = makeDefaults()
        defaults.set(["com.example.kept"], forKey: KeptAppStore.previousDefaultsKey)
        defaults.set([String](), forKey: "messagingBundleIDsV2")
        defaults.set(["com.legacy.chat"], forKey: "messagingBundleIDs")
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(store.bundleIDs, ["com.example.kept"])
    }

    func testMigratesStraightPastV2FoldsV1PinnedDrawerMessaging() {
        // 고정 V2가 없으면 V1·고정·서랍·메시지 목록을 합쳐 이전.
        let defaults = makeDefaults()
        defaults.set(["com.v1.kept"], forKey: "keptAppBundleIDs")  // V1
        defaults.set(["com.pin.app"], forKey: "pinnedAppBundleIDs")
        defaults.set(["com.drawer.app", "com.chat.app"], forKey: "drawerBundleIDs")
        defaults.set(["com.chat.app"], forKey: "messagingBundleIDs")  // V2가 없으면 이전 메시지 키 사용
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(
            store.bundleIDs,
            ["com.v1.kept", "com.pin.app", "com.drawer.app", "com.chat.app"]
        )
    }

    func testMigrationKeepsFinderAndDeduplicates() {
        let defaults = makeDefaults()
        defaults.set(["com.dup", "com.dup", FinderTaskbarPolicy.bundleID], forKey: "keptAppBundleIDs")
        let store = KeptAppStore(defaults: defaults)
        XCTAssertEqual(store.bundleIDs, ["com.dup", FinderTaskbarPolicy.bundleID])
    }

    func testExistingEmptyV3KeyPreventsRemigration() {
        let defaults = makeDefaults()
        defaults.set([String](), forKey: KeptAppStore.defaultsKey)
        defaults.set(["com.example.kept"], forKey: KeptAppStore.previousDefaultsKey)
        defaults.set(["com.chat.app"], forKey: "messagingBundleIDsV2")
        let store = KeptAppStore(defaults: defaults)
        XCTAssertTrue(store.bundleIDs.isEmpty)
    }

    func testMigrationFreezesLegacyKeysReadOnly() {
        // 이전 버전으로 복귀할 수 있도록 V3 이전 시 기존 키 보존.
        let defaults = makeDefaults()
        defaults.set(["com.v1.kept"], forKey: "keptAppBundleIDs")
        defaults.set(["com.pin.app"], forKey: "pinnedAppBundleIDs")
        _ = KeptAppStore(defaults: defaults)
        XCTAssertEqual(defaults.stringArray(forKey: "keptAppBundleIDs"), ["com.v1.kept"])
        XCTAssertEqual(defaults.stringArray(forKey: "pinnedAppBundleIDs"), ["com.pin.app"])
    }
}
