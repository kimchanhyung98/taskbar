import CoreGraphics
import Foundation

/// 전면 창 최소화 직전에 그 아래에 있는 작업표시줄 창을 포커스 인계 대상으로 선택.
/// 화면 기록 권한이 필요한 CG 창 제목 대신 스냅샷 포함 여부로 후보를 제한.
enum MinimizeHandoffTarget {
    struct ZOrderedWindow: Equatable {
        let pid: Int32
        let cgWindowID: CGWindowID
    }

    /// 포커스 인계 직후 클릭도 올바르게 처리하도록 인계받을 창 ID를 예측 상태에 전달.
    enum Verdict: Equatable {
        case switchTo(pid: Int32, cgWindowID: CGWindowID, windowID: WindowID)
        case siblingTakesOver(windowID: WindowID)
        case none
    }

    /// 현재 프로세스를 제외한 일반 레이어 창을 앞에서 뒤로 순회해 대상 아래의 첫 관측 창 선택.
    static func select(zOrder: [ZOrderedWindow], target: WindowRecord, snapshot: DockSnapshot) -> Verdict {
        var start = 0
        if let targetWID = target.cgWindowID,
            let index = zOrder.firstIndex(where: { $0.cgWindowID == targetWID })
        {
            start = index + 1
        }
        var recordsByWID: [CGWindowID: WindowRecord] = [:]
        for record in snapshot.windows.values {
            guard let wid = record.cgWindowID, record.id != target.id else { continue }
            recordsByWID[wid] = record
        }
        for entry in zOrder[start...] {
            guard let record = recordsByWID[entry.cgWindowID] else { continue }
            guard record.status != .minimized, record.status != .hidden else { continue }
            // 같은 앱 안의 포커스 승계는 AppKit에 맡기고, 다른 앱이면 최소화 전에 그 앱을 활성화.
            if record.pid == target.pid {
                return .siblingTakesOver(windowID: record.id)
            }
            return .switchTo(pid: entry.pid, cgWindowID: entry.cgWindowID, windowID: record.id)
        }
        return .none
    }
}
