import ApplicationServices
import XCTest

final class AXWindowReaderResultTests: XCTestCase {
    func testSuccessPreservesOriginalWindowArray() {
        let snapshot = AXWindowSnapshot(
            pid: 42,
            cgWindowID: 123,
            titleRead: .value("test"),
            bounds: nil,
            role: nil,
            subrole: nil,
            isMinimized: false,
            isFocusedWindow: false,
            element: AXUIElementCreateApplication(42)
        )

        let windows = AXWindowReadResult.success([snapshot]).windowsOrEmpty

        XCTAssertEqual(windows.count, 1)
        XCTAssertEqual(windows[0].pid, snapshot.pid)
        XCTAssertEqual(windows[0].cgWindowID, snapshot.cgWindowID)
        XCTAssertEqual(windows[0].title, "test")
    }

    func testUnreadStillMapsToEmptyArrayAndKeepsError() {
        let result = AXWindowReadResult.unread(.cannotComplete)

        XCTAssertTrue(result.windowsOrEmpty.isEmpty)
        guard case .unread(let error) = result else {
            return XCTFail("expected unread")
        }
        XCTAssertEqual(error, .cannotComplete)
    }

    func testTitleReadClassifiesNonEmptyAndKnownEmptyValues() {
        XCTAssertEqual(
            AXWindowTitleRead.classify(result: .success, value: "  Window  " as CFString),
            .value("Window")
        )
        XCTAssertEqual(AXWindowTitleRead.classify(result: .success, value: "" as CFString), .empty)
        XCTAssertEqual(
            AXWindowTitleRead.classify(result: .success, value: " \n\t " as CFString),
            .empty
        )
        XCTAssertEqual(AXWindowTitleRead.classify(result: .noValue, value: nil), .empty)
        XCTAssertEqual(AXWindowTitleRead.classify(result: .attributeUnsupported, value: nil), .empty)
    }

    func testTitleReadKeepsFailuresDistinctFromEmpty() {
        XCTAssertEqual(
            AXWindowTitleRead.classify(result: .cannotComplete, value: nil),
            .unread(.cannotComplete)
        )
        XCTAssertEqual(
            AXWindowTitleRead.classify(result: .success, value: NSNumber(value: 7)),
            .unread(.failure)
        )
    }
}
