import Foundation

final class PlacementEngine {
    /// 닫기 대기 창을 제거하고 기존 창 순서를 유지하며 새 창만 끝에 추가.
    func place(snapshot: DockSnapshot, lifecycle: LifecycleDecision) -> PlacementResult {
        let existingIDs = snapshot.orderedWindowIDs
        let alreadyTracked = existingIDs.contains(lifecycle.windowID)

        switch lifecycle.newStatus {
        case .closedPending:
            return PlacementResult(
                orderedWindowIDs: existingIDs.filter { $0 != lifecycle.windowID }
            )
        default:
            if alreadyTracked {
                return PlacementResult(orderedWindowIDs: existingIDs)
            }

            return PlacementResult(
                orderedWindowIDs: existingIDs + [lifecycle.windowID]
            )
        }
    }
}
