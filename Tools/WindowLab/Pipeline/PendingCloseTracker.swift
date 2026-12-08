import Foundation

final class PendingCloseTracker {
    private static let expirationWindow: TimeInterval = 2.0
    private var requestedAtByWindowID: [WindowID: Date] = [:]

    /// 같은 창의 이전 요청을 최근 닫기 요청으로 교체.
    func track(windowID: WindowID, at timestamp: Date) {
        requestedAtByWindowID[windowID] = timestamp
    }

    /// 닫기 요청 시점부터 2초 이내에 도착한 소멸 관측에만 요청을 한 번 연결.
    func consumeClosedPending(windowID: WindowID, observation: SystemObservation) -> Bool {
        guard observation.kind == .disappeared,
            let requestedAt = requestedAtByWindowID[windowID],
            (0...Self.expirationWindow).contains(observation.timestamp.timeIntervalSince(requestedAt))
        else {
            return false
        }

        requestedAtByWindowID.removeValue(forKey: windowID)
        return true
    }

    /// 기준 시각에서 유효 기간을 지난 요청만 제거.
    func expire(at timestamp: Date) {
        requestedAtByWindowID = requestedAtByWindowID.filter { _, requestedAt in
            timestamp.timeIntervalSince(requestedAt) <= Self.expirationWindow
        }
    }
}
