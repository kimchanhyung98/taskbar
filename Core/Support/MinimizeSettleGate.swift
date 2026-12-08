import Foundation

/// 같은 창에 최소화 직후 활성화 요청이 오면 실제 최소화 확인 또는 최대 대기 시각까지 보류.
enum MinimizeSettleGate {
    enum Verdict: Equatable {
        case dispatchNow
        case hold(until: Date)
    }

    /// 최소화 요청이 실패해도 두 번째 클릭은 최대 1초 후 진행.
    static let maxHold: TimeInterval = 1.0
    /// 최소화 요청 후 2초 동안 복원 경로를 우선하고 조기 포커스·앱 단위 활성화를 생략.
    static let priorWindow: TimeInterval = 2.0

    /// 최소화와 무관한 요청은 즉시 전달하고 같은 창의 복원 요청에만 대기 조건 적용.
    static func verdict(
        requestKind: PlatformActionRequest.ActionKind,
        minimizeDispatchedAt: Date?,
        snapshotConfirmsMinimized: Bool,
        now: Date,
        maxHold: TimeInterval = Self.maxHold
    ) -> Verdict {
        guard requestKind == .activateWindow, let anchor = minimizeDispatchedAt else {
            return .dispatchNow
        }
        let elapsed = now.timeIntervalSince(anchor)
        // 시스템 시각이 이전으로 이동한 경우 클릭을 차단하지 않음.
        if elapsed < 0 { return .dispatchNow }
        if elapsed >= maxHold { return .dispatchNow }
        // 스냅샷에서 최소화를 확인하면 애니메이션이 끝나기 전에도 복원 허용.
        if snapshotConfirmsMinimized { return .dispatchNow }
        return .hold(until: anchor.addingTimeInterval(maxHold))
    }

    /// 최소화 요청 시각부터 2초 이내에 복원 경로를 선택. 음수 경과 시간은 제외.
    static func dispatchPrior(
        minimizeDispatchedAt: Date?,
        now: Date,
        priorWindow: TimeInterval = Self.priorWindow
    ) -> Bool {
        guard let anchor = minimizeDispatchedAt else { return false }
        let elapsed = now.timeIntervalSince(anchor)
        return elapsed >= 0 && elapsed < priorWindow
    }
}
