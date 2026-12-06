import XCTest

/// 앱 드롭과 위치 간격 처리.
final class StripDropRoutingTests: XCTestCase {
    func testApplicationDropIsKept() {
        XCTAssertEqual(StripDropRouting.route(isApplicationDrag: true, isTrashItemDrag: false), .keepApp)
    }

    func testNonApplicationDropIsRejected() {
        XCTAssertEqual(StripDropRouting.route(isApplicationDrag: false, isTrashItemDrag: false), .none)
    }

    // MARK: - 让位空档

    func testGhostInsertsBeforeOrAfterTheAnchor() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "a", after: false), 0)
        XCTAssertEqual(StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "a", after: true), 1)
        XCTAssertEqual(StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "c", after: true), 3)
    }

    /// 锚点是上一帧算的，这一帧那张卡可能已经不在了（应用退出 / 换屏过滤）。
    /// 必须落末尾，绝不能返回越界下标——投影层拿它直接 `insert(at:)`。
    func testGhostFallsToTailWhenAnchorIsGone() {
        let ids = ["a", "b"]
        XCTAssertEqual(StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "gone", after: false), 2)
        XCTAssertEqual(StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: nil, after: true), 2)
        XCTAssertEqual(StripDropRouting.ghostInsertionIndex(orderedIDs: [], targetID: "a", after: true), 0)
    }

    /// **门控的命门**：指针停在空档里时，左右两张卡等距，判定会在「左邻的右边」和
    /// 「右邻的左边」之间摇摆——两者指的是同一个空位。折成序号必须归一，否则每摇摆一次
    /// 就是一趟「位置没变却重算整条任务条」。
    func testEquivalentAnchorsCollapseToTheSameSlot() {
        let ids = ["a", "b", "c"]
        XCTAssertEqual(
            StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "a", after: true),
            StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "b", after: false)
        )
        XCTAssertEqual(
            StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "b", after: true),
            StripDropRouting.ghostInsertionIndex(orderedIDs: ids, targetID: "c", after: false)
        )
    }

    /// 变化门控的判据。同一个空位重复喂必须判为「没变」。
    func testGhostEqualityGatesRedraws() {
        let a = StripDropGhost(zone: .live(bundleID: "com.foo"), insertIndex: 2)
        XCTAssertEqual(a, StripDropGhost(zone: .live(bundleID: "com.foo"), insertIndex: 2))
        XCTAssertNotEqual(a, StripDropGhost(zone: .live(bundleID: "com.foo"), insertIndex: 3))
        XCTAssertNotEqual(a, StripDropGhost(zone: .live(bundleID: "com.other"), insertIndex: 2))
    }

    func testOnlyAnAppDropRemovesTheCursorBadge() {
        XCTAssertTrue(
            StripDropRouting.usesGenericOperation(
                hoveredTarget: .keepApp,
                proposedIsCopy: true,
                sourceAllowsGeneric: true
            )
        )
        for target: StripDropRouting.Target? in [nil, .some(.none)] {
            XCTAssertFalse(
                StripDropRouting.usesGenericOperation(
                    hoveredTarget: target,
                    proposedIsCopy: true,
                    sourceAllowsGeneric: true
                )
            )
        }
    }

    func testBadgeAnswerIsKeptWhenGenericIsNotOffered() {
        for target: StripDropRouting.Target in [.none, .keepApp] {
            // ⌥ held: the source offers copy only.
            XCTAssertFalse(
                StripDropRouting.usesGenericOperation(
                    hoveredTarget: target,
                    proposedIsCopy: true,
                    sourceAllowsGeneric: false
                )
            )
            // A refusal (e.g. Trash items) stays a refusal.
            XCTAssertFalse(
                StripDropRouting.usesGenericOperation(
                    hoveredTarget: target,
                    proposedIsCopy: false,
                    sourceAllowsGeneric: true
                )
            )
        }
    }

    private let home = URL(fileURLWithPath: "/Users/tester", isDirectory: true)
    private let appA = URL(fileURLWithPath: "/Applications/A.app")
    private let appB = URL(fileURLWithPath: "/Applications/B.app")
    private let file = URL(fileURLWithPath: "/Users/tester/Downloads/note.txt")

    func testProvidersStayTheAuthorityWheneverAnyOfThemLoads() {
        // All loaded: the pasteboard is ignored even when it disagrees.
        XCTAssertEqual(
            StripDropRouting.committedURLs(loaded: [appA, file], pasteboard: [appB], homeDirectory: home),
            [appA, file]
        )
        // Partly loaded: only what loaded, never topped up from the pasteboard.
        XCTAssertEqual(
            StripDropRouting.committedURLs(loaded: [nil, file], pasteboard: [appA, file], homeDirectory: home),
            [file]
        )
    }

    func testInProcessDragFallsBackToThePasteboard() {
        // Our popup's provider cannot coerce to URL: every load is nil.
        XCTAssertEqual(StripDropRouting.committedURLs(loaded: [nil], pasteboard: [appA], homeDirectory: home), [appA])
        XCTAssertEqual(StripDropRouting.committedURLs(loaded: [nil, nil], pasteboard: [], homeDirectory: home), [])
    }

    func testCommittedURLsDropTrashItemsFromEitherSource() {
        let homeTrash = URL(fileURLWithPath: "/Users/tester/.Trash/old.txt")
        let volumeTrash = URL(fileURLWithPath: "/.Trashes/501/old.app")
        XCTAssertEqual(
            StripDropRouting.committedURLs(
                loaded: [homeTrash, file, volumeTrash],
                pasteboard: [],
                homeDirectory: home
            ),
            [file]
        )
        XCTAssertEqual(
            StripDropRouting.committedURLs(
                loaded: [nil],
                pasteboard: [homeTrash, appA, volumeTrash],
                homeDirectory: home
            ),
            [appA]
        )
        // Loaded but all in the Trash: the selection is not retried against the pasteboard.
        XCTAssertEqual(StripDropRouting.committedURLs(loaded: [homeTrash], pasteboard: [appA], homeDirectory: home), [])
    }

    func testOnlyAnAppDropSuppressesTheSystemDropAnimation() {
        XCTAssertTrue(StripDropRouting.suppressesSystemDropAnimation(hoveredTarget: .keepApp))
        let others: [StripDropRouting.Target?] = [
            nil, .some(.none),
        ]
        for target in others {
            XCTAssertFalse(
                StripDropRouting.suppressesSystemDropAnimation(hoveredTarget: target),
                "\(String(describing: target))"
            )
        }
    }

    func testOnlyAnAppNotYetAnywhereMayWidenTheBarWhileHovering() {
        XCTAssertTrue(
            StripDropRouting.appDropMayWidenOnHover(
                isRunning: false,
                isFinder: false,
                hasEntryOnStrip: false
            )
        )
        let blockers: [(Bool, Bool, Bool)] = [
            (true, false, false),
            (false, true, false),
            (false, false, true),
        ]
        for b in blockers {
            XCTAssertFalse(
                StripDropRouting.appDropMayWidenOnHover(
                    isRunning: b.0,
                    isFinder: b.1,
                    hasEntryOnStrip: b.2
                ),
                "\(b)"
            )
        }
    }

    /// `/Applications/Safari.app` is a symlink since macOS 13: a link or Finder alias to an app is
    /// that app, resolved to the bundle `Bundle(url:)` can read; a link to anything else is not.
    func testSymlinkAndAliasToAnAppAreThatApp() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("strip-drop-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Fake.app")
        try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.fake", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: app.appendingPathComponent("Contents/Info.plist"))
        let folder = root.appendingPathComponent("Folder")
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("Link.app")
        try fm.createSymbolicLink(at: link, withDestinationURL: app)
        let folderLink = root.appendingPathComponent("FolderLink.app")
        try fm.createSymbolicLink(at: folderLink, withDestinationURL: folder)
        let brokenLink = root.appendingPathComponent("Broken.app")
        try fm.createSymbolicLink(at: brokenLink, withDestinationURL: root.appendingPathComponent("Missing.app"))
        let alias = root.appendingPathComponent("Alias")
        try URL.writeBookmarkData(try app.bookmarkData(options: .suitableForBookmarkFile), to: alias)

        let home = fm.homeDirectoryForCurrentUser
        for item in [app, link, alias] {
            // What the application-drop path reads downstream: the returned URL must open as the bundle.
            let bundleURL = DroppedApplication.bundleURL(for: item, homeDirectory: home)
            XCTAssertEqual(
                bundleURL.flatMap { Bundle(url: $0)?.bundleIdentifier },
                "com.example.fake",
                item.lastPathComponent
            )
        }
        for item in [folder, folderLink, brokenLink] {
            XCTAssertNil(DroppedApplication.bundleURL(for: item, homeDirectory: home), item.lastPathComponent)
        }
        XCTAssertNil(
            DroppedApplication.bundleURL(for: URL(string: "https://example.com/Fake.app")!, homeDirectory: home)
        )
    }

}
