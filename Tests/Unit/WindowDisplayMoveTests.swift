import CoreGraphics
import XCTest

final class WindowDisplayMoveTests: XCTestCase {
    private let a = WindowDisplayAttribution.Display(
        uuid: "A",
        cgFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
        visibleCGFrame: CGRect(x: 0, y: 25, width: 1000, height: 775)
    )
    private let b = WindowDisplayAttribution.Display(
        uuid: "B",
        cgFrame: CGRect(x: 1000, y: -200, width: 2000, height: 1200),
        visibleCGFrame: CGRect(x: 1000, y: -175, width: 2000, height: 1175)
    )

    /// AppKit이 위치를 조금 보정해도 목적 화면에 속하면 성공. 원래 화면으로 돌아온 경우 실패.
    func testLandedOnTargetJudgesByDisplayNotByPixels() {
        let table = WindowDisplayAttribution.Table(displays: [a, b], primaryUUID: "A")
        let nudged = CGRect(x: 1106, y: -70, width: 400, height: 300)  // 요청 프레임에서 가로 6pt, 세로 5pt 보정.
        XCTAssertTrue(WindowDisplayMove.landedOnTarget(actual: nudged, target: "B", table: table))
        let stayed = CGRect(x: 100, y: 125, width: 400, height: 300)
        XCTAssertFalse(WindowDisplayMove.landedOnTarget(actual: stayed, target: "B", table: table))
    }

    func testKeepsOffsetFromSourceVisibleOrigin() {
        let window = CGRect(x: 100, y: 125, width: 400, height: 300)  // A의 사용 가능 영역에서 (100, 100)만큼 이동한 위치.
        let moved = WindowDisplayMove.targetFrame(window: window, from: a, to: b)
        XCTAssertEqual(moved, CGRect(x: 1100, y: -75, width: 400, height: 300))
    }

    func testClampsIntoTargetVisibleArea() {
        let window = CGRect(x: 1900, y: 800, width: 400, height: 300)  // B의 오른쪽 아래 경계 밖에 위치.
        let moved = WindowDisplayMove.targetFrame(window: window, from: b, to: a)
        XCTAssertEqual(moved, CGRect(x: 600, y: 500, width: 400, height: 300))
        XCTAssertTrue(a.visibleCGFrame.contains(moved))
    }

    func testShrinksWindowLargerThanTarget() {
        let window = CGRect(x: 1000, y: -175, width: 1800, height: 1000)
        let moved = WindowDisplayMove.targetFrame(window: window, from: b, to: a)
        XCTAssertEqual(moved.size, CGSize(width: 1000, height: 775))
        XCTAssertEqual(moved.origin, a.visibleCGFrame.origin)
    }

    func testUnknownSourceCentersInTarget() {
        let window = CGRect(x: 5000, y: 5000, width: 400, height: 300)
        let moved = WindowDisplayMove.targetFrame(window: window, from: nil, to: a)
        XCTAssertEqual(moved.midX, a.visibleCGFrame.midX, accuracy: 1)
        XCTAssertEqual(moved.midY, a.visibleCGFrame.midY, accuracy: 1)
        XCTAssertEqual(moved.size, window.size)
    }
}
