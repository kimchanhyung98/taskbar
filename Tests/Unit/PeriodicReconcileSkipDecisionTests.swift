import CoreGraphics
import XCTest

/// 전체 읽기를 강제하는 조건을 각각 변경하고 모든 조건이 안정된 경우의 생략 검증.
final class PeriodicReconcileSkipDecisionTests: XCTestCase {
    /// 전체 읽기 생략이 가능한 안정 상태의 기준 입력.
    private func quietInput() -> PeriodicReconcileSkipDecision.Input {
        PeriodicReconcileSkipDecision.Input(
            captureFailed: false,
            currentCGIDs: [77, 78],
            lastObservedCGIDs: [77, 78],
            dirtySinceLastRead: false,
            hasAbsenceClock: false,
            hasPhantomCandidate: false,
            lastReadWasUnread: false,
            lastRoundChanged: false,
            observerActive: true,
            allSeatsSubscribed: true,
            uptimeSinceLastFullRead: 5
        )
    }

    func testAllQuietSkips() {
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(quietInput()), .skip)
    }

    /// AX 알림 없이 창이 숨겨지면 CG ID와 변경 표시가 그대로일 수 있음.
    /// 화면 표시 여부의 변화만으로도 전체 읽기를 다시 수행.
    func testSeatOnScreenChangeForcesFullRead() {
        var input = quietInput()
        input.seatOnScreenChanged = true
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.seatOnScreenChanged))
    }

    func testCaptureFailureForcesFullRead() {
        var input = quietInput()
        input.captureFailed = true
        // CG 수집 실패를 빈 집합과 혼동하지 않도록 ID가 같아 보여도 전체 읽기 수행.
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.captureFailed))
    }

    func testNeverReadForcesFullRead() {
        var input = quietInput()
        input.lastObservedCGIDs = nil
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.neverRead))
    }

    func testRefreshDueAtBoundaryForcesFullRead() {
        var input = quietInput()
        input.uptimeSinceLastFullRead = input.maxSkipInterval  // 최대 간격에 도달한 즉시 읽기.
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.refreshDue))
        input.uptimeSinceLastFullRead = input.maxSkipInterval - 0.001
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .skip)
    }

    func testInactiveObserverForcesFullRead() {
        var input = quietInput()
        input.observerActive = false
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.observerInactive))
    }

    func testIncompleteSubscriptionForcesFullRead() {
        var input = quietInput()
        input.allSeatsSubscribed = false
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.subscriptionIncomplete))
    }

    func testUnreadLastRoundForcesFullRead() {
        var input = quietInput()
        input.lastReadWasUnread = true
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.lastReadUnread))
    }

    func testDirtyEventsForceFullRead() {
        var input = quietInput()
        input.dirtySinceLastRead = true
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.dirtyEvents))
    }

    func testCGSetChangeForcesFullRead() {
        var input = quietInput()
        input.currentCGIDs = [77]
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.cgSetChanged))
        // 창 ID 증가와 감소 모두 전체 읽기 유발.
        input.currentCGIDs = [77, 78, 79]
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.cgSetChanged))
    }

    func testAbsenceClockForcesFullRead() {
        var input = quietInput()
        input.hasAbsenceClock = true
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.absenceClockRunning))
    }

    func testPhantomCandidateForcesFullRead() {
        var input = quietInput()
        input.hasPhantomCandidate = true
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.phantomCandidate))
    }

    func testUnstableLastRoundForcesFullRead() {
        var input = quietInput()
        input.lastRoundChanged = true
        XCTAssertEqual(PeriodicReconcileSkipDecision.verdict(input), .fullRead(.lastRoundChanged))
    }
}
