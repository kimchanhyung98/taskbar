import Foundation
import XCTest

final class DockSnapshotEqualityTests: XCTestCase {
    func testEquivalentSnapshotsCompareEqual() {
        let id = WindowID(rawValue: "cgw-1")
        let record = WindowRecord(
            id: id,
            appID: AppID(rawValue: "com.example.app"),
            pid: 42,
            bundleIdentifier: "com.example.app",
            title: "Window",
            bounds: CGRect(x: 1, y: 2, width: 300, height: 200),
            status: .inactive,
            cgWindowID: 10,
            isOnDesktop: true,
            groupID: "seat-1"
        )
        let lhs = DockSnapshot(windows: [id: record], orderedWindowIDs: [id])
        let rhs = DockSnapshot(windows: [id: record], orderedWindowIDs: [id])

        XCTAssertEqual(lhs, rhs)
        XCTAssertNotEqual(lhs, .empty)
    }
}

/// 피드백·낙관적 상태가 있을 때만 갱신 타이머를 실행하는 조건 검증.
/// 유휴 상태에서는 0.5초 주기의 Published 갱신과 작업표시줄 재계산 방지.
final class FeedbackTickPolicyTests: XCTestCase {

    // MARK: - 런타임 실행 중 상태별 타이머 동작

    func testIdleDoesNotTick() {
        XCTAssertFalse(
            FeedbackTickPolicy.shouldTick(
                isRunning: true,
                hasFeedbackEntries: false,
                hasOptimisticStates: false
            )
        )
    }

    func testFeedbackOnlyTicks() {
        XCTAssertTrue(
            FeedbackTickPolicy.shouldTick(
                isRunning: true,
                hasFeedbackEntries: true,
                hasOptimisticStates: false
            )
        )
    }

    /// 피드백 표시 1.5초가 끝나도 낙관적 상태의 확정 또는 4초 만료까지 타이머 유지.
    /// 피드백이 비었다는 이유로 예측 상태가 남은 채 갱신을 멈추는 회귀 방지.
    func testOptimisticOnlyTicks() {
        XCTAssertTrue(
            FeedbackTickPolicy.shouldTick(
                isRunning: true,
                hasFeedbackEntries: false,
                hasOptimisticStates: true
            )
        )
    }

    func testBothPresentTicks() {
        XCTAssertTrue(
            FeedbackTickPolicy.shouldTick(
                isRunning: true,
                hasFeedbackEntries: true,
                hasOptimisticStates: true
            )
        )
    }

    // MARK: - 런타임 중지 후 타이머 동작

    /// 정지 뒤 늦게 도착한 detached 작업 결과가 0.5초 갱신 타이머를 다시 시작하지 않도록 차단.
    func testStoppedRuntimeNeverTicksEvenWithPendingWork() {
        XCTAssertFalse(
            FeedbackTickPolicy.shouldTick(
                isRunning: false,
                hasFeedbackEntries: true,
                hasOptimisticStates: true
            )
        )
        XCTAssertFalse(
            FeedbackTickPolicy.shouldTick(
                isRunning: false,
                hasFeedbackEntries: true,
                hasOptimisticStates: false
            )
        )
        XCTAssertFalse(
            FeedbackTickPolicy.shouldTick(
                isRunning: false,
                hasFeedbackEntries: false,
                hasOptimisticStates: true
            )
        )
    }

    func testStoppedRuntimeIdleDoesNotTick() {
        XCTAssertFalse(
            FeedbackTickPolicy.shouldTick(
                isRunning: false,
                hasFeedbackEntries: false,
                hasOptimisticStates: false
            )
        )
    }
}

/// 피드백의 만료·결과 확정 규칙 검증. 모든 항목이 만료되면 갱신 타이머도 종료 가능.
final class IntentFeedbackStateRetentionTests: XCTestCase {

    private let windowID = "cgw-1"

    private func snapshot(status: WindowStatus) -> DockSnapshot {
        let id = WindowID(rawValue: windowID)
        let record = WindowRecord(
            id: id,
            appID: AppID(rawValue: "com.example.app"),
            pid: 1234,
            bundleIdentifier: "com.example.app",
            title: "窗口",
            bounds: nil,
            status: status,
            isOnDesktop: true,
            groupID: windowID
        )
        return DockSnapshot(windows: [id: record], orderedWindowIDs: [id])
    }

    /// 4초 안에 확인되지 않은 pending을 failure로 전환해 무한 대기 방지.
    func testPendingBecomesFailureAfterRetention() {
        var state = IntentFeedbackState()
        let start = Date()
        state.begin(windowID: windowID, action: .minimize, at: start)

        state.reconcile(snapshot: snapshot(status: .inactive), now: start.addingTimeInterval(4.5))

        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .failure)
    }

    /// 최소화 직후 AX 조회가 실패해도 이후 스냅샷에서 최소화가 확인되면 성공으로 정정.
    /// 종료 상태를 모두 건너뛰어 failure에서 success로 바뀌는 경로를 잃는 회귀 방지.
    func testFailureIsUpgradedToSuccessWhenSnapshotLaterConfirms() {
        var state = IntentFeedbackState()
        let start = Date()
        let requestID = state.begin(windowID: windowID, action: .minimize, at: start)

        // 실행 직후 AX 상태를 확인하지 못해 실패로 기록.
        state.finish(requestID, success: false, at: start.addingTimeInterval(0.05))
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .failure)

        // 뒤늦은 실제 스냅샷으로 최소화를 확인하면 성공으로 정정.
        state.reconcile(snapshot: snapshot(status: .minimized), now: start.addingTimeInterval(0.4))
        XCTAssertEqual(
            state.entriesByWindowID[windowID]?.phase,
            .success,
            "failure 必须能被后续真实快照纠正——AX 动作可能已生效而即时回读没跟上"
        )
    }

    func testLateActivationCannotCompleteNewerMinimize() {
        var state = IntentFeedbackState()
        let now = Date()
        let first = state.begin(windowID: windowID, action: .activate, at: now)
        state.begin(windowID: windowID, action: .minimize, at: now)

        state.finish(first, success: true, at: now)
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .pending)
        XCTAssertFalse(state.accept(windowID: windowID, action: .close))
        state.reconcile(snapshot: snapshot(status: .minimized), now: now)
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .success)
    }

    func testLateFailureFromSameActionCannotReplaceCurrentResult() {
        var state = IntentFeedbackState()
        let now = Date()
        let first = state.begin(windowID: windowID, action: .activate, at: now)
        let second = state.begin(windowID: windowID, action: .activate, at: now)
        XCTAssertNotEqual(first, second)

        state.finish(first, success: false, at: now)
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .pending)
        state.finish(second, success: true, at: now)
        state.finish(first, success: false, at: now)
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .success)
    }

    func testActivateSupersedesPendingMinimizeWhileDuplicateCloseWaits() {
        var state = IntentFeedbackState()
        let now = Date()
        let minimize = state.begin(windowID: windowID, action: .minimize, at: now)
        XCTAssertTrue(state.accept(windowID: windowID, action: .activate))
        XCTAssertFalse(state.isExecuting(minimize))
        let activate = state.begin(windowID: windowID, action: .activate, at: now)
        state.finish(minimize, success: false, at: now)
        XCTAssertTrue(state.isExecuting(activate))
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .pending)

        state.finish(activate, success: true, at: now)
        XCTAssertTrue(state.accept(windowID: windowID, action: .close))
        let close = state.begin(windowID: windowID, action: .close, at: now)
        XCTAssertFalse(state.accept(windowID: windowID, action: .close))
        XCTAssertTrue(state.isExecuting(close))
    }

    func testSlowActivationRemainsValidAfterVisibleFeedbackExpires() {
        var state = IntentFeedbackState()
        let now = Date()
        let request = state.begin(windowID: windowID, action: .activate, at: now)
        let active = snapshot(status: .active)
        state.reconcile(snapshot: active, now: now.addingTimeInterval(0.1))
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .success)
        state.reconcile(snapshot: active, now: now.addingTimeInterval(1.7))
        XCTAssertTrue(state.entriesByWindowID.isEmpty)
        XCTAssertTrue(state.isExecuting(request))

        state.finish(request, success: true, at: now.addingTimeInterval(2))
        XCTAssertFalse(state.isExecuting(request))
        XCTAssertTrue(state.entriesByWindowID.isEmpty)
    }

    /// 같은 성공 상태를 반복 확인해도 updatedAt 유지.
    /// 매번 시각을 덮어써 항목과 갱신 타이머가 영구히 남는 회귀 방지.
    func testSuccessIsNotRestampedWhileWindowStaysInTargetState() {
        var state = IntentFeedbackState()
        let start = Date()
        state.begin(windowID: windowID, action: .minimize, at: start)
        state.reconcile(snapshot: snapshot(status: .minimized), now: start.addingTimeInterval(0.2))
        let firstSuccessAt = state.entriesByWindowID[windowID]?.updatedAt
        XCTAssertNotNil(firstSuccessAt)

        // 다음 조회에서도 최소화 상태 유지.
        state.reconcile(snapshot: snapshot(status: .minimized), now: start.addingTimeInterval(0.7))

        XCTAssertEqual(
            state.entriesByWindowID[windowID]?.updatedAt,
            firstSuccessAt,
            "同相位重复对账不能刷新 updatedAt，否则 1.5s retention 永远走不到"
        )
    }

    /// 성공·실패 결과는 1.5초 뒤 제거해 갱신 타이머 종료 허용.
    func testTerminalEntryIsDroppedAfterRetentionSoTheTimerCanStop() {
        var state = IntentFeedbackState()
        let start = Date()
        state.begin(windowID: windowID, action: .minimize, at: start)

        // 실제 최소화 상태를 확인해 성공으로 전환.
        state.reconcile(snapshot: snapshot(status: .minimized), now: start.addingTimeInterval(0.5))
        XCTAssertEqual(state.entriesByWindowID[windowID]?.phase, .success)

        // 결과 표시 1.5초가 지나면 항목을 제거해 빈 상태로 복귀.
        state.reconcile(snapshot: snapshot(status: .minimized), now: start.addingTimeInterval(2.2))
        XCTAssertTrue(
            state.entriesByWindowID.isEmpty,
            "terminal 条目没被清掉的话，按需计时器就永远停不下来"
        )
    }
}
