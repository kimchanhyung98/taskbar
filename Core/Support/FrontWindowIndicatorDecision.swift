import Foundation

/// 가장 최근의 활성화 예측을 우선해 포커스 배경을 표시할 창 슬롯을 결정.
/// 앱 대체 항목과 최소화·숨김 처리 중인 창은 강조 대상에서 제외.
enum FrontWindowIndicatorDecision {
    /// 진행 중인 활성화 중 가장 최근 항목 하나를 선택하고, 없으면 관측에서 확인한 창을 표시.
    static func frontWindowChipIDs(
        items: [StripItem],
        optimisticStates: [String: OptimisticWindowState]
    ) -> Set<String> {
        let candidates = items.filter { !$0.isAppLevelFallback }
        let predicted = candidates.compactMap { item -> (id: String, createdAt: Date)? in
            guard let state = optimisticStates[item.actionWindowID], state.status == .active else {
                return nil
            }
            return (item.id, state.createdAt)
        }
        if let newest = predicted.max(by: { $0.createdAt < $1.createdAt }) {
            return [newest.id]
        }
        let confirmed = candidates.filter { item in
            guard item.status == WindowStatus.active.rawValue else { return false }
            guard let inFlight = optimisticStates[item.actionWindowID] else { return true }
            return inFlight.status == .active
        }
        return Set(confirmed.map(\.id))
    }
}
