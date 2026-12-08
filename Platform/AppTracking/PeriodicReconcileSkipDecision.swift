import CoreGraphics
import Foundation

/// 5초 정기 조정에서 모든 안전 조건을 만족한 PID만 AX 조회 생략.
/// 생략한 차례는 unread와 같이 슬롯·부재 시계·숨은 탭 풀·불필요한 슬롯 후보 상태를 유지.
/// 실패한 CG·AX 조회, 미완료 구독, 이벤트·창 집합·화면 노출 변화가 있으면 전체 조회.
/// 부재 확인과 불필요한 슬롯 정리는 기존 5초 주기를 유지해 최대 10초 유예+5초 조회 지연 보존.
/// 직전 슬롯·탭 풀이 바뀌었으면 계속 조회하고, 조용한 앱도 기본 30초 기한으로 전체 확인.
/// 전면 앱의 이벤트 없는 탭 전환은 별도 2Hz 조회에서도 확인.
enum PeriodicReconcileSkipDecision {
    static let defaultMaxSkipInterval: TimeInterval = 30

    struct Input {
        var captureFailed: Bool
        var currentCGIDs: Set<CGWindowID>
        /// 직전 전체 조회 성공 시의 PID별 CG 창 집합. nil은 성공한 조회가 아직 없음.
        var lastObservedCGIDs: Set<CGWindowID>?
        var dirtySinceLastRead: Bool
        var hasAbsenceClock: Bool
        var hasPhantomCandidate: Bool
        var lastReadWasUnread: Bool
        var lastRoundChanged: Bool
        var observerActive: Bool
        var allSeatsSubscribed: Bool
        var uptimeSinceLastFullRead: TimeInterval
        var maxSkipInterval: TimeInterval = PeriodicReconcileSkipDecision.defaultMaxSkipInterval
        var seatOnScreenChanged: Bool = false
    }

    enum Reason: String, Equatable {
        case captureFailed
        case neverRead
        case refreshDue
        case observerInactive
        case subscriptionIncomplete
        case lastReadUnread
        case dirtyEvents
        case cgSetChanged
        case absenceClockRunning
        case phantomCandidate
        case lastRoundChanged
        case seatOnScreenChanged
    }

    enum Verdict: Equatable {
        case fullRead(Reason)
        case skip
    }

    /// 관측 실패·이벤트 누락 가능성·진행 중 확인을 먼저 검사한 뒤 변화 없는 앱만 생략.
    static func verdict(_ input: Input) -> Verdict {
        if input.captureFailed { return .fullRead(.captureFailed) }
        guard let lastObserved = input.lastObservedCGIDs else { return .fullRead(.neverRead) }
        if input.uptimeSinceLastFullRead >= input.maxSkipInterval { return .fullRead(.refreshDue) }
        if !input.observerActive { return .fullRead(.observerInactive) }
        if !input.allSeatsSubscribed { return .fullRead(.subscriptionIncomplete) }
        if input.lastReadWasUnread { return .fullRead(.lastReadUnread) }
        if input.dirtySinceLastRead { return .fullRead(.dirtyEvents) }
        if input.currentCGIDs != lastObserved { return .fullRead(.cgSetChanged) }
        // AX 알림 없이 숨긴 창은 CG ID 집합이 그대로여도 화면 노출 변경으로 확인.
        if input.seatOnScreenChanged { return .fullRead(.seatOnScreenChanged) }
        if input.hasAbsenceClock { return .fullRead(.absenceClockRunning) }
        if input.hasPhantomCandidate { return .fullRead(.phantomCandidate) }
        if input.lastRoundChanged { return .fullRead(.lastRoundChanged) }
        return .skip
    }
}
