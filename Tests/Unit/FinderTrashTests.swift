import XCTest

final class FinderTrashTests: XCTestCase {
    func testTrashPathsMatchWholeComponentsOnlyInsideATrash() {
        let home = URL(fileURLWithPath: "/Users/me", isDirectory: true)
        let inside = [
            "/Users/me/.Trash/a.txt", "/Users/me/.Trash/Folder/", "/Users/me/.Trash/App.app",
            "/.Trashes/501/a.txt", "/Volumes/Disk/.Trashes/501/a.txt",
        ]
        let outside = [
            "/Users/me/.Trash", "/Users/me/.Trash/", "/Users/me/.TrashCan/a.txt", "/Users/me/Desktop/.Trash/a.txt",
            "/Users/other/.Trash/a.txt", "/Volumes/Disk/.Trashes/501", "/Volumes/Disk/Folder/.Trashes/501/a.txt",
            "/Users/me/Desktop/a.txt",
        ]
        for path in inside {
            XCTAssertTrue(TrashPath.isInsideTrash(URL(fileURLWithPath: path), homeDirectory: home), path)
        }
        for path in outside {
            XCTAssertFalse(TrashPath.isInsideTrash(URL(fileURLWithPath: path), homeDirectory: home), path)
        }
        XCTAssertFalse(TrashPath.isInsideTrash(URL(string: "https://example.com/.Trash/a")!, homeDirectory: home))
    }

    func testTrashItemDragsAreRefusedEverywhereOnTheBar() {
        for isApp in [false, true] {
            XCTAssertEqual(StripDropRouting.route(isApplicationDrag: isApp, isTrashItemDrag: true), .none)
        }
    }

}
