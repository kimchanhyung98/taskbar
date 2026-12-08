import Foundation

enum DecisionKind: String, Hashable, Codable, Sendable {
    case knownWindow
    case newWindow
    case ambiguous
}

enum Confidence: String, Hashable, Codable, Sendable {
    case high
    case medium
    case low
}

/// 관측한 창에 부여한 ID와 매칭 근거.
struct IdentityDecision: Hashable, Sendable {
    let kind: DecisionKind
    let windowID: WindowID
    let confidence: Confidence
    let reason: String
}

/// 관측 시점의 창 상태 전이와 후속 플랫폼 요청.
struct LifecycleDecision: Hashable, Sendable {
    let windowID: WindowID
    let newStatus: WindowStatus
    let requests: [PlatformActionRequest]
    let observedAt: Date
}

struct PlacementResult: Hashable, Sendable {
    let orderedWindowIDs: [WindowID]
}

/// 창 기록과 표시 순서를 함께 반영하는 상태 변경.
struct StateUpdate: Hashable, Sendable {
    let windowID: WindowID
    let windowRecord: WindowRecord?
    let orderedWindowIDs: [WindowID]
}
