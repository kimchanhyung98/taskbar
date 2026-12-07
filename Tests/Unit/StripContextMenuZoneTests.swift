import XCTest

@testable import Taskbar

final class StripContextMenuZoneTests: XCTestCase {
    private let bounds = CGRect(x: 0, y: 0, width: 400, height: 30)

    func testEmptyTaskAreaOpensBarMenu() {
        XCTAssertTrue(StripContextMenuZone.claims(point: CGPoint(x: 8, y: 15), chipFrames: [], bounds: bounds))
    }

    func testScrollClippedTasksKeepTheirOwnMenu() {
        let frames = [
            CGRect(x: -30, y: 0, width: 171, height: 30),
            CGRect(x: 141, y: 0, width: 171, height: 30),
        ]
        for x in [0, 140, 141, 311] {
            XCTAssertFalse(StripContextMenuZone.claims(point: CGPoint(x: x, y: 15), chipFrames: frames, bounds: bounds))
        }
        XCTAssertTrue(StripContextMenuZone.claims(point: CGPoint(x: 312, y: 15), chipFrames: frames, bounds: bounds))
        XCTAssertFalse(StripContextMenuZone.claims(point: CGPoint(x: -15, y: 15), chipFrames: frames, bounds: bounds))
        XCTAssertFalse(StripContextMenuZone.claims(point: CGPoint(x: 320, y: 31), chipFrames: frames, bounds: bounds))
    }
}
