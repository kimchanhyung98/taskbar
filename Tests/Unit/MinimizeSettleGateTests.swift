import XCTest

@testable import Taskbar

final class MinimizeSettleGateTests: XCTestCase {
    /// 기준 시각을 참조 시각 0으로 고정해 경과값을 그대로 비교.
    /// 1000 + 0.65 같은 덧셈의 Double 반올림으로 경계값 검증이 흔들리는 현상 방지.
    private let anchor = Date(timeIntervalSinceReferenceDate: 0)

    private func verdict(
        kind: PlatformActionRequest.ActionKind = .activateWindow,
        hasAnchor: Bool = true,
        confirmed: Bool,
        elapsed: TimeInterval
    ) -> MinimizeSettleGate.Verdict {
        MinimizeSettleGate.verdict(
            requestKind: kind,
            minimizeDispatchedAt: hasAnchor ? anchor : nil,
            snapshotConfirmsMinimized: confirmed,
            now: anchor.addingTimeInterval(elapsed)
        )
    }

    /// 활성화 이외의 동작은 최근 최소화 요청이 있어도 즉시 실행.
    func testNonActivateKindsAlwaysDispatch() {
        let kinds: [PlatformActionRequest.ActionKind] = [.minimizeWindow, .hideApp, .closeWindow, .quitApp, .newWindow]
        for kind in kinds {
            XCTAssertEqual(verdict(kind: kind, confirmed: false, elapsed: 0.1), .dispatchNow)
        }
    }

    /// 최소화 요청 시각이 없으면 대기 생략.
    func testNoAnchorDispatches() {
        XCTAssertEqual(verdict(hasAnchor: false, confirmed: false, elapsed: 0.1), .dispatchNow)
    }

    /// `.minimized` 확인 시 즉시 실행해 최소화와 후속 활성화의 쓰기 순서 보장.
    /// 기존 0.65초 대기는 반응 지연과 Finder의 887ms 창 누락 사례로 제거.
    /// 실행 계층에서 knownMinimized 순서를 적용하고 earlyFocus와 앱 대체 경로를 차단.
    func testConfirmedDispatchesImmediately() {
        for elapsed in [0.05, 0.2, 0.5, 0.99] {
            XCTAssertEqual(verdict(confirmed: true, elapsed: elapsed), .dispatchNow, "elapsed=\(elapsed)")
        }
    }

    /// 최소화가 확인되지 않으면 정해진 최대 대기 시각까지 보류.
    func testUnconfirmedHoldsToMaxHold() {
        for elapsed in [0.1, 0.5, 0.9] {
            XCTAssertEqual(
                verdict(confirmed: false, elapsed: elapsed),
                .hold(until: anchor.addingTimeInterval(MinimizeSettleGate.maxHold)),
                "elapsed=\(elapsed)"
            )
        }
    }

    /// 최대 대기 시간이 지나면 확인 여부와 관계없이 실행. 실행 계층의 최근 최소화 보호는 유지.
    func testPastMaxHoldDispatchesEvenUnconfirmed() {
        XCTAssertEqual(verdict(confirmed: false, elapsed: 1.1), .dispatchNow)
    }

    /// 최소화 확인과 최대 대기 시간 초과가 겹쳐도 즉시 실행.
    func testConfirmedPastMaxHoldStillDispatches() {
        XCTAssertEqual(verdict(confirmed: true, elapsed: 1.2), .dispatchNow)
    }

    /// 재평가해도 대기 시각은 앞당기지 않으며 실행 판정 뒤에는 다시 보류하지 않음.
    func testDeadlineMonotonicAcrossReevaluation() {
        var lastDeadline = Date.distantPast
        var dispatched = false
        for elapsed in stride(from: 0.05, through: 1.3, by: 0.05) {
            switch verdict(confirmed: false, elapsed: elapsed) {
            case .hold(let until):
                XCTAssertFalse(dispatched, "즉시 실행을 결정한 뒤에는 다시 대기하지 않는다(경과 시간 \(elapsed)초)")
                XCTAssertGreaterThanOrEqual(until, lastDeadline)
                lastDeadline = until
            case .dispatchNow:
                dispatched = true
            }
        }
        XCTAssertTrue(dispatched)
    }

    /// 요청 시각이 미래인 시계 이상 상황에서는 기본 즉시 실행 경로 사용.
    func testNegativeElapsedDispatches() {
        XCTAssertEqual(verdict(confirmed: false, elapsed: -0.5), .dispatchNow)
    }

    /// 경과 시간이 maxHold와 같으면 확인 전이라도 실행.
    func testBoundaryEquality() {
        XCTAssertEqual(verdict(confirmed: false, elapsed: MinimizeSettleGate.maxHold), .dispatchNow)
    }

    /// 경과 시간이 [0, priorWindow) 범위일 때만 최근 최소화로 판정. 경계·시각 누락·시계 이상은 제외.
    func testDispatchPrior() {
        func prior(_ elapsed: TimeInterval, hasAnchor: Bool = true) -> Bool {
            MinimizeSettleGate.dispatchPrior(
                minimizeDispatchedAt: hasAnchor ? anchor : nil,
                now: anchor.addingTimeInterval(elapsed)
            )
        }
        XCTAssertTrue(prior(0))
        XCTAssertTrue(prior(0.1))
        XCTAssertTrue(prior(1.5))
        XCTAssertTrue(prior(1.99))
        XCTAssertFalse(prior(MinimizeSettleGate.priorWindow))
        XCTAssertFalse(prior(2.5))
        XCTAssertFalse(prior(-0.5))
        XCTAssertFalse(prior(0.1, hasAnchor: false))
    }
}
