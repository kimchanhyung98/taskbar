import XCTest

final class HoverPollThrottleTests: XCTestCase {
    func testFirstEventRunsImmediately() {
        var t = HoverPollThrottle(minInterval: 1.0 / 30.0)
        XCTAssertEqual(t.eventArrived(now: 100), .run)
    }

    func testEventInsideWindowSchedulesOneTrailing() {
        var t = HoverPollThrottle(minInterval: 0.033)
        _ = t.eventArrived(now: 100)
        guard case .scheduleTrailing(let after) = t.eventArrived(now: 100.010) else {
            return XCTFail("제한 구간 끝에 마지막 이벤트 처리를 예약해야 한다")
        }
        XCTAssertEqual(after, 0.023, accuracy: 0.0001)
        // 마지막 이벤트 처리가 예약됐으면 같은 구간의 후속 이벤트는 생략.
        XCTAssertEqual(t.eventArrived(now: 100.015), .drop)
        XCTAssertEqual(t.eventArrived(now: 100.020), .drop)
    }

    func testTrailingFiredResetsWindowFromFireTime() {
        var t = HoverPollThrottle(minInterval: 0.033)
        _ = t.eventArrived(now: 100)
        _ = t.eventArrived(now: 100.010)
        t.trailingFired(now: 100.033)
        // 마지막 처리 시각부터 새 제한 구간을 시작하고 구간 종료 후 다시 허용.
        XCTAssertNotEqual(t.eventArrived(now: 100.040), .run)
        XCTAssertEqual(t.eventArrived(now: 100.070), .run)
    }

    func testQuietGapRunsImmediately() {
        var t = HoverPollThrottle(minInterval: 0.033)
        _ = t.eventArrived(now: 100)
        XCTAssertEqual(t.eventArrived(now: 105), .run)
    }

    func testResetClearsPendingTrailing() {
        var t = HoverPollThrottle(minInterval: 0.033)
        _ = t.eventArrived(now: 100)
        _ = t.eventArrived(now: 100.010)  // 후속 처리 예약.
        t.reset()
        XCTAssertEqual(t.eventArrived(now: 100.011), .run)
    }
}
