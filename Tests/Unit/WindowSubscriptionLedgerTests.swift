import ApplicationServices
import CoreGraphics
import XCTest

final class WindowSubscriptionLedgerTests: XCTestCase {
    private typealias Ledger = WindowSubscriptionLedger<String>
    private let all: [WindowSubscriptionItem] = WindowSubscriptionItem.allCases

    /// 항목별 결과로 구독 시도를 실행하며 미지정 항목에는 기본 결과 적용.
    @discardableResult
    private func attempt(
        _ ledger: inout Ledger,
        cg: CGWindowID = 7,
        element: String,
        kind: WindowSubscriptionAttemptKind,
        now: TimeInterval,
        results: [WindowSubscriptionItem: AXError] = [:],
        defaultResult: AXError = .success
    ) -> (instanceID: UInt64, previousInstanceID: UInt64?, items: [WindowSubscriptionItem]) {
        let begun = ledger.beginAttempt(cgWindowID: cg, element: element, kind: kind, now: now)
        var sawFailure = false
        for item in begun.items {
            let result = results[item] ?? defaultResult
            ledger.record(cgWindowID: cg, item: item, result: result)
            switch result {
            case .success, .notificationAlreadyRegistered, .notificationUnsupported: break
            default: sawFailure = true
            }
            if result == .invalidUIElement { break }
        }
        ledger.finishAttempt(cgWindowID: cg, now: now, sawFailure: sawFailure)
        return begun
    }

    func testFreshWindowIsInitialAndThenFastPath() {
        var ledger = Ledger()
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 0), .initial)
        let begun = attempt(&ledger, element: "E1", kind: .initial, now: 0)
        XCTAssertEqual(begun.items, all)
        XCTAssertTrue(ledger.isCovered(cgWindowID: 7))
        XCTAssertNil(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 100))
    }

    func testNewElementRenewsWithFreshInstanceAndResetItems() {
        var ledger = Ledger()
        let first = attempt(&ledger, element: "E1", kind: .initial, now: 0)
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E2", now: 0.1), .renewal)
        let renewed = attempt(&ledger, element: "E2", kind: .renewal, now: 0.1)
        XCTAssertEqual(renewed.items, all)
        XCTAssertEqual(renewed.previousInstanceID, first.instanceID)
        XCTAssertNotEqual(renewed.instanceID, first.instanceID)
        XCTAssertEqual(ledger.record(for: 7)?.element, "E2")
        XCTAssertNil(ledger.cgWindowID(forElement: "E1"))
    }

    /// 이전 요소 소멸 후 새 요소가 오면 사용하지 않은 인스턴스 ID로 최초 구독.
    func testDestroyOfCurrentElementRemovesRecordAndNeverReusesInstance() {
        var ledger = Ledger()
        let first = attempt(&ledger, element: "E1", kind: .initial, now: 0)
        let hit = ledger.noteDestroyed(element: "E1")
        XCTAssertEqual(hit?.cgWindowID, 7)
        XCTAssertEqual(hit?.removedInstanceID, first.instanceID)
        XCTAssertNil(ledger.record(for: 7))
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E2", now: 0.1), .initial)
        let second = attempt(&ledger, element: "E2", kind: .initial, now: 0.1)
        XCTAssertGreaterThan(second.instanceID, first.instanceID)
    }

    /// 이전 요소의 구독 실패 직후 새 요소가 오면 지연 없이 갱신해 소멸 알림 공백 방지.
    func testNewElementAfterAFailedSubscriptionRenewsImmediately() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0, results: [.destroyed: .cannotComplete])
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E2", now: 0.05), .renewal)
        attempt(&ledger, element: "E2", kind: .renewal, now: 0.05)
        XCTAssertTrue(ledger.isCovered(cgWindowID: 7))
    }

    /// 프로세스 관찰자가 재생성되어도 세션 공통 ID 공급원으로 인스턴스 ID 중복 방지.
    func testInstanceIDsAreUniqueAcrossLedgersSharingASource() {
        let ids = WindowSubscriptionInstanceIDs()
        var first = Ledger(instanceIDs: ids)
        let a = attempt(&first, element: "E1", kind: .initial, now: 0)
        var second = Ledger(instanceIDs: ids)
        let b = attempt(&second, element: "E1", kind: .initial, now: 0)
        XCTAssertNotEqual(a.instanceID, b.instanceID)
    }

    /// 새 요소 구독 뒤 도착한 이전 요소의 소멸 알림은 새 구독을 제거하지 않음.
    func testLateDestroyOfReplacedElementKeepsNewRegistration() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0)
        attempt(&ledger, element: "E2", kind: .renewal, now: 5)
        XCTAssertNil(ledger.noteDestroyed(element: "E1"))
        XCTAssertEqual(ledger.record(for: 7)?.element, "E2")
        XCTAssertTrue(ledger.isCovered(cgWindowID: 7))
    }

    func testTimeoutBacksOffAndNeverGivesUp() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0, results: [.destroyed: .cannotComplete])
        XCTAssertFalse(ledger.isCovered(cgWindowID: 7))
        var now: TimeInterval = 0
        for expectedDelay in [1.0, 5, 15, 60, 60, 60] {
            let retryAt = ledger.record(for: 7)!.retryAt
            XCTAssertEqual(retryAt - now, expectedDelay, accuracy: 0.0001)
            XCTAssertNil(ledger.attemptKind(cgWindowID: 7, element: "E1", now: retryAt - 0.01))
            XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E1", now: retryAt), .retry)
            now = retryAt
            attempt(&ledger, element: "E1", kind: .retry, now: now, results: [.destroyed: .cannotComplete])
        }
        attempt(&ledger, element: "E1", kind: .retry, now: now + 60)
        XCTAssertTrue(ledger.isCovered(cgWindowID: 7))
    }

    /// 첫 항목 실패 후 나머지가 대기 중이면 retryAt 이후에만 재시도.
    func testFailedPlusPendingIsRetryOnlyWhenDue() {
        var ledger = Ledger()
        let begun = ledger.beginAttempt(cgWindowID: 7, element: "E1", kind: .initial, now: 0)
        XCTAssertEqual(begun.items.first, .destroyed)
        ledger.record(cgWindowID: 7, item: .destroyed, result: .cannotComplete)
        ledger.finishAttempt(cgWindowID: 7, now: 0, sawFailure: true)
        XCTAssertNil(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 0.5))
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 1), .retry)
        let retry = ledger.beginAttempt(cgWindowID: 7, element: "E1", kind: .retry, now: 1)
        XCTAssertEqual(retry.items, all)
        XCTAssertEqual(retry.instanceID, begun.instanceID)
    }

    func testNonCriticalGapIsNotCoveredAndRetried() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0, results: [.titleChanged: .cannotComplete])
        XCTAssertFalse(ledger.isCovered(cgWindowID: 7))
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 1), .retry)
        let retry = attempt(&ledger, element: "E1", kind: .retry, now: 1)
        XCTAssertEqual(retry.items, [.titleChanged])
        XCTAssertTrue(ledger.isCovered(cgWindowID: 7))
    }

    func testRetryTimeLimitStopStaysDueWithoutBackoff() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0, results: [.deminiaturized: .cannotComplete])
        let stepBefore = ledger.record(for: 7)!.step
        _ = ledger.beginAttempt(cgWindowID: 7, element: "E1", kind: .retry, now: 1)
        // 호출 전 시간 제한 도달은 새로운 실패로 계산하지 않음.
        ledger.finishAttempt(cgWindowID: 7, now: 1.06, sawFailure: false)
        XCTAssertEqual(ledger.record(for: 7)!.retryAt, 1.06, accuracy: 0.0001)
        XCTAssertEqual(ledger.record(for: 7)!.step, stepBefore)
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 1.06), .retry)
    }

    func testInvalidElementIsDeadUntilANewElementAppears() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0, results: [.destroyed: .invalidUIElement])
        XCTAssertTrue(ledger.record(for: 7)!.isDead)
        XCTAssertFalse(ledger.isCovered(cgWindowID: 7))
        XCTAssertNil(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 100))
        XCTAssertEqual(ledger.attemptKind(cgWindowID: 7, element: "E2", now: 0.1), .renewal)
    }

    func testUnsupportedCountsAsCoveredAndIsNotRetried() {
        var ledger = Ledger()
        attempt(&ledger, element: "E1", kind: .initial, now: 0, results: [.titleChanged: .notificationUnsupported])
        XCTAssertTrue(ledger.isCovered(cgWindowID: 7))
        XCTAssertNil(ledger.attemptKind(cgWindowID: 7, element: "E1", now: 100))
    }

    func testRetainDropsOnlyWindowsOutsideKeep() {
        var ledger = Ledger()
        attempt(&ledger, cg: 7, element: "E7", kind: .initial, now: 0)
        attempt(&ledger, cg: 8, element: "E8", kind: .initial, now: 0)
        let dropped = ledger.retain(keep: [7])
        XCTAssertEqual(dropped.map(\.cgWindowID), [8])
        XCTAssertNotNil(ledger.record(for: 7))
        XCTAssertNil(ledger.cgWindowID(forElement: "E8"))
        ledger.removeAll()
        XCTAssertNil(ledger.record(for: 7))
    }

    // MARK: - 창 알림 구독 시도 조건

    func testInitialAttemptStillSendsCriticalItemsAfterATimeout() {
        typealias Policy = WindowSubscriptionAttemptPolicy
        XCTAssertEqual(
            Policy.step(item: .miniaturized, index: 1, sawTimeout: true, elapsed: 0.1, timeLimit: nil),
            .send
        )
        XCTAssertEqual(
            Policy.step(item: .deminiaturized, index: 2, sawTimeout: true, elapsed: 0.2, timeLimit: nil),
            .skip
        )
        XCTAssertEqual(
            Policy.step(item: .titleChanged, index: 3, sawTimeout: false, elapsed: 0.3, timeLimit: nil),
            .send
        )
    }

    func testRetryStopsAtTimeoutAndAtTimeLimitButAlwaysSendsFirst() {
        typealias Policy = WindowSubscriptionAttemptPolicy
        XCTAssertEqual(Policy.step(item: .destroyed, index: 0, sawTimeout: false, elapsed: 0.2, timeLimit: 0.05), .send)
        XCTAssertEqual(
            Policy.step(item: .miniaturized, index: 1, sawTimeout: false, elapsed: 0.06, timeLimit: 0.05),
            .stop(.retryTimeLimit)
        )
        XCTAssertEqual(
            Policy.step(item: .miniaturized, index: 1, sawTimeout: true, elapsed: 0.01, timeLimit: 0.05),
            .stop(nil)
        )
    }

    // MARK: - 창 알림 구독 재시도 순서

    private typealias Candidate = WindowSubscriptionRetryCandidate<String>

    func testPickIsEarliestDueAndSkipsInvalid() {
        let candidates = [
            Candidate(pid: 1, cgWindowID: 10, element: "a", retryAt: 5),
            Candidate(pid: 2, cgWindowID: 20, element: "b", retryAt: 1),
            Candidate(pid: 1, cgWindowID: 11, element: "c", retryAt: 3),
        ]
        XCTAssertEqual(WindowSubscriptionRetryScheduler.pick(candidates) { _ in true }.picked?.cgWindowID, 20)
        // 가장 이른 후보가 필터링되거나 교체되어 무효이면 다음 후보 선택.
        let choice = WindowSubscriptionRetryScheduler.pick(candidates) { $0.cgWindowID != 20 }
        XCTAssertEqual(choice.picked?.cgWindowID, 11)
        XCTAssertEqual(choice.skippedInvalid, 1)
    }

    /// 600초 동안 5초마다 재시도 슬롯 하나 처리. 계속 실패하는 창은 매번 60초 대기.
    private func simulate(
        _ start: [Candidate],
        keepsFailing: Set<CGWindowID>
    ) -> [CGWindowID: Int] {
        var pending = start
        var served: [CGWindowID: Int] = [:]
        var now: TimeInterval = 0
        while now <= 600 {
            let due = pending.filter { $0.retryAt <= now }
            if let picked = WindowSubscriptionRetryScheduler.pick(due, isValid: { _ in true }).picked {
                served[picked.cgWindowID, default: 0] += 1
                pending.removeAll { $0 == picked }
                if keepsFailing.contains(picked.cgWindowID) {
                    pending.append(
                        Candidate(
                            pid: picked.pid,
                            cgWindowID: picked.cgWindowID,
                            element: picked.element,
                            retryAt: now + 60
                        )
                    )
                }
            }
            now += 5
        }
        return served
    }

    /// 앞선 창 12개가 계속 실패해도 대기 중인 13번째 창 처리.
    func testFrontSeatsThatKeepFailingCannotStarveALaterSeat() {
        var start = (0..<12).map {
            Candidate(
                pid: 1,
                cgWindowID: CGWindowID(100 + $0),
                element: "a\($0)",
                retryAt: TimeInterval($0) * 5 - 60
            )
        }
        start.append(Candidate(pid: 1, cgWindowID: 999, element: "late", retryAt: 0))
        let served = simulate(start, keepsFailing: Set((0..<12).map { CGWindowID(100 + $0) }))
        XCTAssertEqual(served[999], 1)
    }

    /// 한 앱의 창 12개가 계속 실패해도 다른 앱의 대기 중인 창 처리.
    func testFailingAppCannotStarveAnotherApp() {
        var start = (0..<12).map {
            Candidate(
                pid: 1,
                cgWindowID: CGWindowID(100 + $0),
                element: "a\($0)",
                retryAt: TimeInterval($0) * 5 - 60
            )
        }
        start.append(Candidate(pid: 2, cgWindowID: 200, element: "b", retryAt: 0))
        let served = simulate(start, keepsFailing: Set((0..<12).map { CGWindowID(100 + $0) }))
        XCTAssertEqual(served[200], 1)
    }
}
