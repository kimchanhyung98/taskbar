import Foundation

/// WindowLab의 관측 결과 보관. 제품 앱의 스냅샷은 AppTracker가 구성.
@MainActor
final class DockState {
    private(set) var snapshot: DockSnapshot = .empty

    /// 창 기록과 표시 순서를 하나의 스냅샷으로 반영.
    func commit(_ update: StateUpdate) {
        var next = snapshot
        if let windowRecord = update.windowRecord {
            next.windows[windowRecord.id] = windowRecord
        } else {
            next.windows.removeValue(forKey: update.windowID)
        }
        next.orderedWindowIDs = update.orderedWindowIDs
        guard next != snapshot else { return }
        snapshot = next
    }
}
