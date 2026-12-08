import Foundation

/// 잦은 포인터 이동을 제한하면서 포인터가 마지막으로 멈춘 위치도 한 번 확인.
struct HoverPollThrottle {
    let minInterval: TimeInterval
    private(set) var lastRunAt: TimeInterval = -.infinity
    private(set) var trailingScheduled = false

    enum Verdict: Equatable {
        case run
        case scheduleTrailing(after: TimeInterval)
        case drop
    }

    /// 간격이 지나면 즉시 실행하고, 간격 안에서는 마지막 위치를 확인할 타이머 하나만 예약.
    mutating func eventArrived(now: TimeInterval) -> Verdict {
        let elapsed = now - lastRunAt
        if elapsed >= minInterval {
            lastRunAt = now
            return .run
        }
        if trailingScheduled { return .drop }
        trailingScheduled = true
        return .scheduleTrailing(after: minInterval - elapsed)
    }

    /// 예약했던 마지막 검사를 실행한 시각부터 다음 간격 계산.
    mutating func trailingFired(now: TimeInterval) {
        trailingScheduled = false
        lastRunAt = now
    }

    /// 감시 재설치 시 이전 예약과 경과 시간 초기화.
    mutating func reset() {
        lastRunAt = -.infinity
        trailingScheduled = false
    }
}
