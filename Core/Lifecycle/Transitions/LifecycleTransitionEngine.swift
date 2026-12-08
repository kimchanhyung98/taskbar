import Foundation

final class LifecycleTransitionEngine {
    /// 관측 이벤트를 창 상태로 변환하고 해당 시각을 함께 전달.
    func transition(
        identity: IdentityDecision,
        observation: SystemObservation,
        snapshot: DockSnapshot
    ) -> LifecycleDecision {
        let existingStatus = snapshot.windows[identity.windowID]?.status
        let status: WindowStatus
        switch observation.kind {
        case .appeared, .restored, .unhidden:
            status = observation.isFocusedWindow ? .active : .inactive
        case .titleChanged, .unchanged:
            // AX 또는 앱 창 목록이 최소화 해제를 확인할 때만 현재 포커스로 재판정.
            if observation.source == .accessibility || observation.source == .appWindowInventory,
                observation.isMinimized == false
            {
                status = observation.isFocusedWindow ? .active : .inactive
            } else {
                status = existingStatus ?? .inactive
            }
        case .minimized:
            status = .minimized
        case .hidden:
            status = .hidden
        case .disappeared:
            status = .disappeared
        }
        return LifecycleDecision(
            windowID: identity.windowID,
            newStatus: status,
            requests: [],
            observedAt: observation.timestamp
        )
    }
}
