import CoreGraphics
import Foundation

/// 모든 화면의 공유 순서가 확정된 뒤 표시 대상만 화면별로 필터링.
/// 순서 저장소에 필터 결과를 보내면 다른 화면의 항목이 없는 것으로 처리됨.
struct StripDisplayFilter: Equatable {
    enum Subject: Equatable {
        case launcher
        case runningWithoutWindow(displayUUID: String?)
        case window(displayUUID: String?)
    }

    let scope: String?
    let connectedUUIDs: Set<String>
    let primaryUUID: String?

    static let unfiltered = StripDisplayFilter(scope: nil, connectedUUIDs: [], primaryUUID: nil)

    static func forTaskbar(
        on display: String?,
        buttonScope: TaskbarDisplayButtonScope,
        connectedUUIDs: Set<String>,
        primaryUUID: String?
    ) -> StripDisplayFilter {
        guard let display, buttonScope != .allDisplays else { return .unfiltered }
        if buttonScope == .mainAndOwningDisplay, display == (primaryUUID ?? connectedUUIDs.min()) {
            return .unfiltered
        }
        return Self(scope: display, connectedUUIDs: connectedUUIDs, primaryUUID: primaryUUID)
    }

    /// 실행기는 모든 화면에 표시. 창과 실행 중인 앱은 소속 화면이 없으면 주 화면 또는 UUID 정렬상 첫 화면에 표시.
    func shows(_ subject: Subject) -> Bool {
        guard let scope else { return true }
        switch subject {
        case .launcher:
            return true
        case .runningWithoutWindow(let key), .window(let key):
            guard let key, connectedUUIDs.contains(key) else {
                return scope == (primaryUUID ?? connectedUUIDs.min())
            }
            return key == scope
        }
    }
}

struct SuspendedWindowDesktopMoves {
    // 최소화·숨김 상태에서는 실제 창이 원래 화면에 남을 수 있어, 드롭 시점의 대상 Space를 기억.
    // 빈 목록은 대상 화면은 알지만 Space를 읽지 못한 경우.
    private var spacesByGroupAndDisplay: [String: [String: [Int]]] = [:]

    /// 이동한 그룹과 대상 화면에 드롭 시점의 Space를 기록.
    mutating func record(groupID: String, displayUUID: String, spaceID: Int?) {
        spacesByGroupAndDisplay[groupID, default: [:]][displayUUID] = spaceID.map { [$0] } ?? []
    }

    func spaceIDs(for item: StripItem) -> [Int]? {
        item.displayUUID.flatMap { spacesByGroupAndDisplay[item.id]?[$0] }
    }

    /// 최소화·숨김이 해제되거나 창이 없어지면 임시 이동 기록 정리.
    mutating func reconcile(with snapshot: DockSnapshot) {
        guard !spacesByGroupAndDisplay.isEmpty else { return }
        let groups = Set(StripItem.items(from: snapshot).filter(\.isMinimizedOrHidden).map(\.id))
        spacesByGroupAndDisplay = spacesByGroupAndDisplay.filter { groups.contains($0.key) }
    }
}

struct TaskbarDesktopFilter {
    private struct Membership {
        let displayUUID: String?
        let spaceIDs: [Int]
    }

    private var lastMembershipByGroup: [String: Membership] = [:]

    /// 현재 목록에서 최소화·숨김 상태인 그룹만 마지막 Space 기록 유지.
    mutating func retainSuspendedMembership(items: [StripItem]) {
        guard !lastMembershipByGroup.isEmpty else { return }
        let suspended = Set(items.filter(\.isMinimizedOrHidden).map(\.id))
        lastMembershipByGroup = lastMembershipByGroup.filter { suspended.contains($0.key) }
    }

    /// 소속 화면과 Space를 모두 확인한 창 중 현재 데스크톱 밖에 있는 항목만 숨김.
    mutating func hiddenWindowIDs(
        items: [StripItem],
        currentSpaceByDisplay: [String: Int],
        moves: SuspendedWindowDesktopMoves = SuspendedWindowDesktopMoves(),
        spaceIDs: (CGWindowID) -> [Int]?
    ) -> Set<String> {
        var nextMembership: [String: Membership] = [:]
        var hidden: Set<String> = []
        for item in items where !item.isAppLevelFallback {
            guard let cgID = item.cgWindowID else { continue }
            let previous = lastMembershipByGroup[item.id]
            let suspended = item.isMinimizedOrHidden
            // 숨은 창의 드롭 위치, 같은 화면에서 마지막으로 읽은 소속, 실제 조회 결과 순으로 사용.
            let moved = suspended ? moves.spaceIDs(for: item) : nil
            let cached = suspended && previous?.displayUUID == item.displayUUID ? previous?.spaceIDs : nil
            let membership = moved ?? cached ?? spaceIDs(cgID)
            // 이동을 되돌리거나 조회에 실패한 경우를 위해 실제 창에서 마지막으로 읽은 소속은 따로 보존.
            if moved == nil, let membership, !membership.isEmpty {
                nextMembership[item.id] = Membership(displayUUID: item.displayUUID, spaceIDs: membership)
            } else {
                nextMembership[item.id] = previous
            }
            if let membership, !membership.isEmpty, let display = item.displayUUID,
                let currentSpace = currentSpaceByDisplay[display],
                !membership.contains(currentSpace)
            {
                hidden.insert(item.id)
            }
        }
        lastMembershipByGroup = nextMembership
        return hidden
    }
}
