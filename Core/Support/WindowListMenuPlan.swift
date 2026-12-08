import Foundation

/// 앱 단위 항목의 컨텍스트 메뉴에 표시할 창. 전면·최소화 상태를 구분.
struct WindowMenuEntry: Equatable {
    enum Marker: Equatable {
        case none
        /// 해당 앱의 전면 창을 체크 표시로 구분.
        case front
        /// 그룹 전체가 최소화된 경우 마름모로 표시하고 선택 시 복원.
        case minimized
    }

    /// 메뉴에서 선택한 그룹을 활성화할 대표 창 ID.
    let actionWindowID: String
    let title: String
    let marker: Marker
}

enum WindowListMenuPlan {
    /// AX를 동기 조회하지 않고 현재 스냅샷에서 같은 앱의 네이티브 탭 그룹을 한 행으로 구성.
    static func entries(
        snapshot: DockSnapshot,
        bundleID: String,
        fallbackTitle: String,
        pid: pid_t? = nil
    ) -> [WindowMenuEntry] {
        var groups: [[WindowRecord]] = []
        var indexByGroup: [String: Int] = [:]
        for id in snapshot.orderedWindowIDs {
            guard let record = snapshot.windows[id],
                record.bundleIdentifier == bundleID,
                pid == nil || record.pid == pid,
                // 앱 대체 항목과 닫기 대기·소멸 상태의 창은 목록에서 제외.
                !record.groupID.hasPrefix("app-"),
                record.status != .closedPending,
                record.status != .disappeared
            else { continue }
            if let idx = indexByGroup[record.groupID] {
                groups[idx].append(record)
            } else {
                indexByGroup[record.groupID] = groups.count
                groups.append([record])
            }
        }
        return groups.map { members in
            // 그룹의 활성 창, 최소화·숨김이 아닌 첫 창, 첫 구성원 순으로 대표 선택.
            let representative =
                members.first { $0.status == .active }
                ?? members.first { $0.status != .minimized && $0.status != .hidden }
                ?? members[0]
            let marker: WindowMenuEntry.Marker
            if representative.status == .active {
                marker = .front
            } else if members.allSatisfy({ $0.status == .minimized }) {
                marker = .minimized
            } else {
                marker = .none
            }
            return WindowMenuEntry(
                actionWindowID: representative.id.rawValue,
                title: WindowDisplayTitle.resolve(
                    rawTitle: representative.title,
                    fallbackName: fallbackTitle
                ),
                marker: marker
            )
        }
    }

    /// 같은 실행 프로세스의 전면 창, 비최소화 창, 최소화 창 순으로 선택.
    static func preferredWindow(snapshot: DockSnapshot, bundleID: String, pid: pid_t) -> String? {
        let windows = entries(snapshot: snapshot, bundleID: bundleID, fallbackTitle: "", pid: pid)
        return (windows.first { $0.marker == .front } ?? windows.first { $0.marker != .minimized } ?? windows.first)?
            .actionWindowID
    }
}
