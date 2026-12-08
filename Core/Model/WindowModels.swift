import CoreGraphics
import Foundation

struct WindowRecord: Hashable, Sendable {
    let id: WindowID
    let appID: AppID
    let pid: Int32
    let bundleIdentifier: String?
    var title: String
    var bounds: CGRect?
    var status: WindowStatus
    var cgWindowID: CGWindowID?
    var isOnDesktop: Bool
    /// 같은 물리 창의 네이티브 탭은 활성 탭의 CGWindowID가 바뀌어도 그룹 ID를 공유.
    /// 별도 그룹이 없으면 창 ID를 사용해 독립 항목으로 표시.
    var groupID: String
    /// 최소화·숨김 상태에서는 마지막으로 보인 화면 UUID 유지. 위치를 모르면 nil.
    var displayUUID: String?

    init(
        id: WindowID,
        appID: AppID,
        pid: Int32,
        bundleIdentifier: String?,
        title: String,
        bounds: CGRect?,
        status: WindowStatus,
        cgWindowID: CGWindowID? = nil,
        isOnDesktop: Bool = false,
        groupID: String = "",
        displayUUID: String? = nil
    ) {
        self.id = id
        self.appID = appID
        self.pid = pid
        self.bundleIdentifier = bundleIdentifier
        self.title = title
        self.bounds = bounds
        self.status = status
        self.cgWindowID = cgWindowID
        self.isOnDesktop = isOnDesktop
        self.groupID = groupID.isEmpty ? id.rawValue : groupID
        self.displayUUID = displayUUID
    }
}

enum WindowStatus: String, Hashable, Codable, Sendable {
    case active
    case inactive
    case minimized
    case hidden
    case closedPending
    case disappeared
}

/// 활성화·최소화·숨김 직후 UI와 다음 클릭에 쓸 예측 상태. 관측 일치 또는 시간 초과 시 해제.
/// 전면 앱은 매번 시스템에서 확인하며 닫기·종료는 상태 예측 대상에서 제외.
struct OptimisticWindowState: Hashable, Sendable {
    let status: WindowStatus
    let createdAt: Date
    /// 복원 애니메이션 또는 최소화 뒤 포커스 인계 동안 다른 창의 일시적 활성 관측을 유예.
    let focusHandoffGrace: Bool
    /// 사용자가 클릭한 창과 구분하기 위한 시스템 포커스 인계 예측 표시.
    let systemPredicted: Bool

    init(status: WindowStatus, createdAt: Date, focusHandoffGrace: Bool = false, systemPredicted: Bool = false) {
        self.status = status
        self.createdAt = createdAt
        self.focusHandoffGrace = focusHandoffGrace
        self.systemPredicted = systemPredicted
    }
}

extension OptimisticWindowState {
    /// Finder 복원 애니메이션 중 이전 창이 활성으로 관측될 수 있어 인계 예측을 1.5초 보호.
    static let handoffSupersessionGrace: TimeInterval = 1.5

    /// 시스템이 예측한 활성 창이 실제로 최소화·숨김이면 즉시 예측 해제. 사용자 복원 클릭은 유지.
    static func systemPredictionFalsified(state: OptimisticWindowState, actual: WindowStatus) -> Bool {
        guard state.systemPredicted, state.status == .active else { return false }
        return actual == .minimized || actual == .hidden
    }

    /// 같은 프로세스의 다른 창이 활성으로 확인되면 기존 활성 예측 해제.
    static func supersededByActiveSibling(
        windowID: String,
        state: OptimisticWindowState,
        now: Date,
        optimisticStates: [String: OptimisticWindowState],
        snapshot: DockSnapshot,
        handoffGraceEnabled: Bool
    ) -> Bool {
        guard state.status == .active else { return false }
        guard let record = snapshot.windows[WindowID(rawValue: windowID)] else { return false }
        let crediblyActiveSibling = snapshot.windows.values.contains { sibling in
            guard sibling.pid == record.pid, sibling.id != record.id, sibling.status == .active else {
                return false
            }
            // 방금 숨기거나 최소화한 창의 활성 관측은 포커스 인계의 근거에서 제외.
            let inFlight = optimisticStates[sibling.id.rawValue]?.status
            return inFlight != .minimized && inFlight != .hidden
        }
        guard crediblyActiveSibling else { return false }
        // 인계 유예 중에도 다른 창에 활성화 요청이 있으면 기존 예측을 해제.
        guard handoffGraceEnabled,
            state.focusHandoffGrace,
            now.timeIntervalSince(state.createdAt) <= Self.handoffSupersessionGrace
        else { return true }
        let siblingActivationClicked = optimisticStates.contains { key, sibling in
            guard key != windowID, sibling.status == .active else { return false }
            guard let siblingRecord = snapshot.windows[WindowID(rawValue: key)] else { return false }
            return siblingRecord.pid == record.pid
        }
        return siblingActivationClicked
    }

    /// 같은 앱의 다른 창에 아직 관측으로 확인되지 않은 활성화 요청이 있는지 판정.
    static func siblingActivationInFlight(
        windowID: String,
        optimisticStates: [String: OptimisticWindowState],
        snapshot: DockSnapshot
    ) -> Bool {
        guard let record = snapshot.windows[WindowID(rawValue: windowID)] else { return false }
        let ownActivationCreatedAt: Date? = {
            guard let own = optimisticStates[windowID], own.status == .active else { return nil }
            return own.createdAt
        }()
        return optimisticStates.contains { key, state in
            guard key != windowID, state.status == .active else { return false }
            guard let sibling = snapshot.windows[WindowID(rawValue: key)] else { return false }
            guard sibling.pid == record.pid, sibling.status != .active else { return false }
            // 현재 창의 활성화 요청이 더 최근이면 두 번째 클릭에서 정상적으로 최소화.
            if let own = ownActivationCreatedAt, own > state.createdAt { return false }
            return true
        }
    }
}
