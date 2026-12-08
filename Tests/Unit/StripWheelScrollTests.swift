import AppKit
import XCTest

@testable import Taskbar

final class StripWheelScrollTests: XCTestCase {
    private func input(
        dx: CGFloat = 0,
        dy: CGFloat,
        precise: Bool,
        inverted: Bool
    ) -> StripWheelScroll.Input {
        StripWheelScroll.Input(
            deltaX: dx,
            deltaY: dy,
            hasPreciseDeltas: precise,
            isDirectionInverted: inverted
        )
    }

    // MARK: - 가로 스크롤로 처리하지 않는 입력

    func testNoVerticalComponentIsNotClaimed() {
        XCTAssertNil(StripWheelScroll.horizontalStep(for: input(dx: 12, dy: 0, precise: true, inverted: true)))
        XCTAssertNil(StripWheelScroll.horizontalStep(for: input(dy: 0, precise: false, inverted: false)))
    }

    /// 가로 이동이 우세한 제스처는 NSScrollView의 기본 관성·탄성 스크롤에 위임.
    func testHorizontallyDominantGestureIsNotClaimed() {
        XCTAssertNil(StripWheelScroll.horizontalStep(for: input(dx: 30, dy: 4, precise: true, inverted: true)))
        XCTAssertNil(StripWheelScroll.horizontalStep(for: input(dx: -30, dy: 4, precise: true, inverted: true)))
        // 두 축이 같으면 기본 처리 유지. 세로 이동이 더 클 때만 가로 이동으로 변환.
        XCTAssertNil(StripWheelScroll.horizontalStep(for: input(dx: 8, dy: 8, precise: true, inverted: true)))
    }

    func testVerticallyDominantGestureIsClaimedEvenWithSomeHorizontalDrift() {
        XCTAssertNotNil(StripWheelScroll.horizontalStep(for: input(dx: 3, dy: 20, precise: true, inverted: true)))
    }

    // MARK: - 단계식 마우스 휠 입력

    /// 이산 휠의 방향별 이동량은 기존 sign * deltaY * 56 계산과 일치.
    func testDiscreteWheelMatchesTheShippedFeel() {
        let table: [(dy: CGFloat, inverted: Bool, expected: CGFloat)] = [
            (1, false, 56), (-1, false, -56),
            (1, true, -56), (-1, true, 56),
        ]
        for row in table {
            XCTAssertEqual(
                StripWheelScroll.horizontalStep(for: input(dy: row.dy, precise: false, inverted: row.inverted)),
                row.expected,
                "dy=\(row.dy) inverted=\(row.inverted)"
            )
        }
    }

    func testDiscreteWheelStepIsClamped() {
        XCTAssertEqual(
            StripWheelScroll.horizontalStep(for: input(dy: 10, precise: false, inverted: false)),
            StripWheelScroll.maxStep
        )
        XCTAssertEqual(
            StripWheelScroll.horizontalStep(for: input(dy: -10, precise: false, inverted: false)),
            -StripWheelScroll.maxStep
        )
    }

    // MARK: - 연속 스크롤 이동량 처리

    /// 연속 이벤트의 delta는 이미 포인트 단위. wheelSpeed 배율과 상한 없이 1:1 전달해 관성 유지.
    func testPreciseDeltasArePassedThroughOneToOne() {
        let table: [(dy: CGFloat, inverted: Bool, expected: CGFloat)] = [
            (7, false, 7), (-7, false, -7),
            (7, true, -7), (-7, true, 7),
            (400, true, -400),
        ]
        for row in table {
            XCTAssertEqual(
                StripWheelScroll.horizontalStep(for: input(dy: row.dy, precise: true, inverted: row.inverted)),
                row.expected,
                "dy=\(row.dy) inverted=\(row.inverted)"
            )
        }
    }

    /// 같은 delta라도 연속 이벤트에는 이산 휠의 배율을 적용하지 않음.
    func testPreciseDeltasAreNotAmplifiedLikeAWheelNotch() {
        let precise = StripWheelScroll.horizontalStep(for: input(dy: 1, precise: true, inverted: false))
        let discrete = StripWheelScroll.horizontalStep(for: input(dy: 1, precise: false, inverted: false))
        XCTAssertEqual(precise, 1)
        XCTAssertEqual(discrete, StripWheelScroll.wheelSpeed)
    }
}

@MainActor
final class WheelScrollTargetTests: XCTestCase {
    func testSelectsTheScrollViewUnderTheWheelArea() throws {
        let window = makeWindow()
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let left = NSScrollView(frame: NSRect(x: 0, y: 0, width: 150, height: 100))
        let right = NSScrollView(frame: NSRect(x: 200, y: 0, width: 150, height: 100))
        root.addSubview(left)
        root.addSubview(right)
        let interceptor = WheelScrollInterceptorView(frame: NSRect(x: 225, y: 20, width: 100, height: 50))
        root.addSubview(interceptor)

        XCTAssertTrue(interceptor.resolveScrollViewIfNeeded() === right)
    }

    func testMovingTheWheelAreaReplacesTheCachedScrollView() throws {
        let window = makeWindow()
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        let left = NSScrollView(frame: NSRect(x: 0, y: 0, width: 150, height: 100))
        let right = NSScrollView(frame: NSRect(x: 200, y: 0, width: 150, height: 100))
        root.addSubview(left)
        root.addSubview(right)
        let interceptor = WheelScrollInterceptorView(frame: NSRect(x: 25, y: 20, width: 100, height: 50))
        root.addSubview(interceptor)
        XCTAssertTrue(interceptor.resolveScrollViewIfNeeded() === left)

        interceptor.setFrameOrigin(NSPoint(x: 225, y: 20))

        XCTAssertTrue(interceptor.resolveScrollViewIfNeeded() === right)
    }

    func testCachedScrollViewInAnotherWindowIsRejected() throws {
        let window = makeWindow()
        let otherWindow = makeWindow()
        defer {
            window.close()
            otherWindow.close()
        }
        let root = try XCTUnwrap(window.contentView)
        let otherRoot = try XCTUnwrap(otherWindow.contentView)
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 150, height: 100))
        root.addSubview(scroll)
        let interceptor = WheelScrollInterceptorView(frame: NSRect(x: 25, y: 20, width: 100, height: 50))
        root.addSubview(interceptor)
        XCTAssertTrue(interceptor.resolveScrollViewIfNeeded() === scroll)

        otherRoot.addSubview(scroll)

        XCTAssertNil(interceptor.resolveScrollViewIfNeeded())
        let replacement = NSScrollView(frame: NSRect(x: 0, y: 0, width: 150, height: 100))
        root.addSubview(replacement)
        XCTAssertTrue(interceptor.resolveScrollViewIfNeeded() === replacement)
    }

    func testEmptyWheelAreaDoesNotSelectAScrollView() throws {
        let window = makeWindow()
        defer { window.close() }
        let root = try XCTUnwrap(window.contentView)
        root.addSubview(NSScrollView(frame: NSRect(x: 0, y: 0, width: 150, height: 100)))
        let interceptor = WheelScrollInterceptorView(frame: .zero)
        root.addSubview(interceptor)

        XCTAssertNil(interceptor.resolveScrollViewIfNeeded())
    }

    func testDetachedHierarchyDoesNotSelectAScrollView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 150, height: 100))
        root.addSubview(NSScrollView(frame: root.bounds))
        let interceptor = WheelScrollInterceptorView(frame: root.bounds)
        root.addSubview(interceptor)

        XCTAssertNil(interceptor.resolveScrollViewIfNeeded())
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        return window
    }
}
