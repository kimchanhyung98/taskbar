import XCTest

@testable import Taskbar

final class WindowTitleSettleTests: XCTestCase {

    private func feed(_ settle: inout WindowTitleSettle, _ title: String, at t: TimeInterval) -> [String: String] {
        settle.observe(rawTitles: ["w": title], now: t)
    }

    func testFirstChangesFollowImmediately() {
        var settle = WindowTitleSettle()
        XCTAssertEqual(feed(&settle, "A", at: 0), [:])
        XCTAssertEqual(feed(&settle, "B", at: 1), [:])
        XCTAssertEqual(feed(&settle, "C", at: 2), [:])
        XCTAssertEqual(feed(&settle, "D", at: 3), [:])  // 세 번째 변경까지 새 제목 반영.
        XCTAssertNil(settle.nextReleaseAt)
    }

    func testFourthChangeInsideWindowFreezesOnDisplayedTitle() {
        var settle = WindowTitleSettle()
        _ = feed(&settle, "A", at: 0)
        _ = feed(&settle, "B", at: 1)
        _ = feed(&settle, "A", at: 2)
        _ = feed(&settle, "B", at: 3)
        XCTAssertEqual(feed(&settle, "A", at: 4), ["w": "B"])  // 네 번째 변경부터 B로 고정.
        XCTAssertEqual(settle.nextReleaseAt, 6)  // 4 + quietInterval
    }

    func testContinuousFlippingNeverReleases() {
        var settle = WindowTitleSettle()
        var t: TimeInterval = 0
        var titles = ["A", "B"]
        for _ in 0..<20 {
            _ = feed(&settle, titles[0], at: t)
            titles.swapAt(0, 1)
            t += 1
        }
        // 20초 동안 매초 제목이 바뀌어도 네 번째 변경부터 같은 제목으로 고정.
        XCTAssertEqual(feed(&settle, "A", at: t), ["w": "B"])
        XCTAssertEqual(feed(&settle, "A", at: t + 1.5), ["w": "B"])  // 변경 없이 1.5초가 지나도 고정 유지.
        XCTAssertEqual(feed(&settle, "A", at: t + 2), [:])  // 변경 없이 2초가 지나면 고정 해제.
    }

    func testReleasesToLatestAfterQuietInterval() {
        var settle = WindowTitleSettle()
        _ = feed(&settle, "A", at: 0)
        _ = feed(&settle, "B", at: 1)
        _ = feed(&settle, "A", at: 2)
        _ = feed(&settle, "B", at: 3)
        XCTAssertEqual(feed(&settle, "Final", at: 4), ["w": "B"])
        XCTAssertEqual(feed(&settle, "Final", at: 5.9), ["w": "B"])  // 고정 해제 대기 시간 미충족.
        XCTAssertEqual(feed(&settle, "Final", at: 6), [:])  // 고정을 해제해 최신 제목 반영.
        XCTAssertNil(settle.nextReleaseAt)
    }

    func testChangesOutsideMemoryWindowDoNotCount() {
        var settle = WindowTitleSettle()
        _ = feed(&settle, "A", at: 0)
        _ = feed(&settle, "B", at: 1)
        _ = feed(&settle, "C", at: 2)
        _ = feed(&settle, "D", at: 3)
        // 6초 구간에서 앞선 변경이 빠지면 다음 변경은 새 구간의 첫 변경으로 처리.
        XCTAssertEqual(feed(&settle, "E", at: 10), [:])
        XCTAssertEqual(feed(&settle, "F", at: 10.5), [:])
    }

    func testForgetsCardsThatLeftAndStartsNewOnesAtCurrentTitle() {
        var settle = WindowTitleSettle()
        _ = settle.observe(rawTitles: ["w": "A"], now: 0)
        for (i, title) in ["B", "A", "B", "A"].enumerated() {
            _ = settle.observe(rawTitles: ["w": title], now: TimeInterval(i + 1))
        }
        XCTAssertNotNil(settle.nextReleaseAt)
        // 항목이 한 차례 사라지면 이력을 지워 다시 나타날 때 제목 고정 해제.
        XCTAssertEqual(settle.observe(rawTitles: [:], now: 5), [:])
        XCTAssertNil(settle.nextReleaseAt)
        XCTAssertEqual(settle.observe(rawTitles: ["w": "B"], now: 5.5), [:])
        XCTAssertEqual(settle.observe(rawTitles: ["w": "A"], now: 6), [:])
    }

    func testFrozenCardsAreIndependent() {
        var settle = WindowTitleSettle()
        _ = settle.observe(rawTitles: ["x": "A", "y": "P"], now: 0)
        for (i, title) in ["B", "A", "B", "A"].enumerated() {
            _ = settle.observe(rawTitles: ["x": title, "y": "P"], now: TimeInterval(i + 1))
        }
        // x의 다섯 번째 변경은 B로 고정하고 첫 변경인 y는 그대로 표시.
        XCTAssertEqual(settle.observe(rawTitles: ["x": "C", "y": "Q"], now: 5), ["x": "B"])
    }
}
