import XCTest

@MainActor
final class DrawerStoreMigrationTests: XCTestCase {
    func testStartupMigratesLegacyTaskbarPinsBeforeImportingStartMenuPins() {
        let priorLists: [[String]?] = [nil, ["com.example.legacy"]]
        for existingDrawer in priorLists {
            let suite = UUID().uuidString
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            if let existingDrawer { defaults.set(existingDrawer, forKey: "drawerBundleIDs") }

            let kept = KeptAppStore(defaults: defaults)
            let pins = DrawerStore(defaults: defaults) { [self.dockTile(id: "com.example.imported")] }
            XCTAssertEqual(kept.bundleIDs, (existingDrawer ?? []) + [FinderTaskbarPolicy.bundleID])
            XCTAssertEqual(pins.bundleIDs, existingDrawer ?? ["com.example.imported"])
            XCTAssertFalse(kept.contains("com.example.imported"))

            pins.add("com.example.newPin")
            let reopenedKept = KeptAppStore(defaults: defaults)
            XCTAssertEqual(reopenedKept.bundleIDs, kept.bundleIDs)
            XCTAssertFalse(reopenedKept.contains("com.example.newPin"))
        }
    }

    func testDrawerStoreMigratesLaunchFavoriteKey() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["com.example.fav1", "com.example.fav2"], forKey: "launchFavoriteBundleIDs")
        defaults.set(["com.example.existing"], forKey: "drawerBundleIDs")
        let migrated = DrawerStore(defaults: defaults) {
            XCTFail("기존 목록이 있으면 Dock을 읽지 않아야 함")
            return nil
        }
        XCTAssertEqual(migrated.bundleIDs, ["com.example.existing", "com.example.fav1", "com.example.fav2"])
        XCTAssertNil(defaults.stringArray(forKey: "launchFavoriteBundleIDs"))
    }

    func testFirstLaunchImportsAppTilesOnceInDockOrder() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let finderURL = URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app")
        let tiles: [Any] = [
            dockTile(id: "com.example.second"),
            "malformed",
            ["tile-type": "spacer-tile"],
            ["tile-type": "directory-tile", "tile-data": ["bundle-identifier": "com.example.folder"]],
            dockTile(url: "file:///Applications/document.txt"),
            dockTile(url: "https://example.com/Sample.app"),
            dockTile(url: finderURL.absoluteString),
            dockTile(url: finderURL.path),
            dockTile(id: "com.example.second"),
            dockTile(id: "com.example.first"),
        ]
        let store = DrawerStore(defaults: defaults) { tiles }
        XCTAssertEqual(store.bundleIDs, ["com.example.second", "com.apple.finder", "com.example.first"])
        for id in store.bundleIDs { store.remove(id) }

        let reopened = DrawerStore(defaults: defaults) {
            XCTFail("직접 비운 목록은 다시 채우지 않아야 함")
            return tiles
        }
        XCTAssertEqual(reopened.bundleIDs, [])
    }

    func testUnreadableDockRetriesButAnEmptyDockIsImportedOnlyOnce() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertTrue(DrawerStore(defaults: defaults) { nil }.bundleIDs.isEmpty)
        XCTAssertNil(defaults.object(forKey: "drawerBundleIDs"))
        XCTAssertTrue(DrawerStore(defaults: defaults) { [] }.bundleIDs.isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs"), [])
    }

    func testLegacyFavoritesWithoutCurrentPinsTakePrecedenceOverDock() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["com.example.favorite"], forKey: "launchFavoriteBundleIDs")
        let store = DrawerStore(defaults: defaults) {
            XCTFail("이전 즐겨찾기가 있으면 먼저 이전해야 함")
            return nil
        }
        XCTAssertEqual(store.bundleIDs, ["com.example.favorite"])
        XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs"), store.bundleIDs)
    }

    private func dockTile(id: String? = nil, url: String? = nil) -> [String: Any] {
        var data: [String: Any] = [:]
        data["bundle-identifier"] = id
        if let url { data["file-data"] = ["_CFURLString": url] }
        return ["tile-type": "file-tile", "tile-data": data]
    }

    func testOrderMigrationKeepsMissingPinsAndPersistsReordering() {
        let suite = UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["a", "hidden", "b", "a", ""], forKey: "drawerBundleIDs")
        defaults.set(["b", "removed", "a"], forKey: "drawerDisplayOrder")
        let store = DrawerStore(defaults: defaults) {
            XCTFail("기존 목록 보존")
            return nil
        }
        XCTAssertEqual(store.bundleIDs, ["b", "a", "hidden"])
        store.move("b", to: "hidden")
        XCTAssertEqual(store.bundleIDs, ["a", "hidden", "b"])
        let reopened = DrawerStore(defaults: defaults) {
            XCTFail("기존 목록 보존")
            return nil
        }
        XCTAssertEqual(reopened.bundleIDs, ["a", "hidden", "b"])
        reopened.remove("hidden")
        reopened.add("c")
        XCTAssertEqual(defaults.stringArray(forKey: "drawerDisplayOrder"), ["a", "b", "c"])
        XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs"), ["a", "b", "c"])
    }
}
