import ApplicationServices
import CoreGraphics
import Foundation

/// 슬롯별 AX 알림 네 종류. 해제·보존에 필요한 파괴·최소화 알림을 먼저 등록.
enum WindowSubscriptionItem: Int, CaseIterable, Comparable {
    case destroyed
    case miniaturized
    case deminiaturized
    case titleChanged

    /// 최초·갱신 등록에서는 앞선 시간 초과에도 시도해 수신 가능한 파괴·최소화 알림 보호.
    var isCritical: Bool { self == .destroyed || self == .miniaturized }

    var logName: String {
        switch self {
        case .destroyed: return "destroyed"
        case .miniaturized: return "miniaturized"
        case .deminiaturized: return "deminiaturized"
        case .titleChanged: return "titleChanged"
        }
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
}

enum WindowSubscriptionItemState: Equatable {
    case pending
    case done
    case unsupported
    case failed
}

enum WindowSubscriptionAttemptKind: String, Codable, Equatable {
    /// 새 슬롯이거나 이전 요소가 파괴되어 해당 CG ID의 기록이 없는 상태.
    case initial
    /// 창을 숨겼다 다시 표시해 같은 CG ID에 새 AX 요소가 연결된 상태. 이전 구독 재사용 불가.
    case renewal
    /// 같은 요소에 미등록·실패 항목이 남아 있고 재시도 대기가 지난 상태.
    case retry
}

enum WindowSubscriptionStop: String, Codable, Equatable {
    case completed
    /// 시간 초과 뒤 비핵심 알림은 다음 재시도로 보류.
    case timeoutSkippedRest
    /// 재시도 중 다음 호출 전에 시간 예산 소진.
    case retryTimeLimit
    /// kAXErrorInvalidUIElement로 요소 무효 확인.
    case dead
}

/// CG ID와 AX 요소를 함께 식별해 창별 알림 등록 상태 관리.
/// 같은 창이 숨었다 다시 나타나 새 요소를 받으면 재등록하고 실패한 등록은 완료로 취급하지 않음.
/// 이 타입은 등록부만 관리하며 AX 호출이나 슬롯 해제는 수행하지 않음.
struct WindowSubscriptionLedger<Element: Hashable> {
    struct Record {
        var element: Element
        var instanceID: UInt64
        var items: [WindowSubscriptionItem: WindowSubscriptionItemState]
        var step: Int
        var retryAt: TimeInterval
        var isDead: Bool
    }

    /// 실패 후 1·5·15·60초 대기. 일시적 시간 초과가 영구 구독 누락으로 남지 않도록 60초 재시도 유지.
    static var backoff: [TimeInterval] { [1, 5, 15, 60] }

    private(set) var records: [CGWindowID: Record] = [:]
    private var cgIDByElement: [Element: CGWindowID] = [:]
    /// 같은 세션의 등록부가 공유하여 프로세스 관측자를 제거·재생성해도 구독 ID 재사용 방지.
    private let instanceIDs: WindowSubscriptionInstanceIDs

    init(instanceIDs: WindowSubscriptionInstanceIDs = WindowSubscriptionInstanceIDs()) {
        self.instanceIDs = instanceIDs
    }

    /// 새 요소는 즉시 갱신하고 같은 요소의 미완료 항목만 재시도 기한 이후 허용.
    func attemptKind(cgWindowID: CGWindowID, element: Element, now: TimeInterval) -> WindowSubscriptionAttemptKind? {
        guard let record = records[cgWindowID] else { return .initial }
        // 새 요소의 등록을 늦추면 다시 숨길 때 파괴 알림을 놓칠 수 있으므로 대기 없이 갱신.
        if record.element != element { return .renewal }
        if record.isDead || Self.isCovered(record) { return nil }
        return now >= record.retryAt ? .retry : nil
    }

    func isCovered(cgWindowID: CGWindowID) -> Bool {
        records[cgWindowID].map(Self.isCovered) ?? false
    }

    func record(for cgWindowID: CGWindowID) -> Record? { records[cgWindowID] }

    func cgWindowID(forElement element: Element) -> CGWindowID? { cgIDByElement[element] }

    /// 최초·갱신 시 새 구독 ID를 만들고 재시도는 기존 ID를 유지하며 남은 알림을 등록 순으로 반환.
    mutating func beginAttempt(
        cgWindowID: CGWindowID,
        element: Element,
        kind: WindowSubscriptionAttemptKind,
        now: TimeInterval
    ) -> (instanceID: UInt64, previousInstanceID: UInt64?, items: [WindowSubscriptionItem]) {
        var previousInstanceID: UInt64?
        if kind != .retry || records[cgWindowID] == nil {
            if let old = records[cgWindowID] {
                previousInstanceID = old.instanceID
                cgIDByElement.removeValue(forKey: old.element)
            }
            records[cgWindowID] = Record(
                element: element,
                instanceID: instanceIDs.next(),
                items: Dictionary(uniqueKeysWithValues: WindowSubscriptionItem.allCases.map { ($0, .pending) }),
                step: 0,
                retryAt: now,
                isDead: false
            )
            cgIDByElement[element] = cgWindowID
        }
        let record = records[cgWindowID]!
        let items = WindowSubscriptionItem.allCases.filter {
            let state = record.items[$0] ?? .pending
            return state == .pending || state == .failed
        }
        return (record.instanceID, previousInstanceID, items)
    }

    /// AXObserverAddNotification 결과를 성공·미지원·실패·요소 무효로 구분해 기록.
    mutating func record(cgWindowID: CGWindowID, item: WindowSubscriptionItem, result: AXError) {
        guard records[cgWindowID] != nil else { return }
        switch result {
        case .success, .notificationAlreadyRegistered:
            records[cgWindowID]?.items[item] = .done
        case .notificationUnsupported:
            records[cgWindowID]?.items[item] = .unsupported
        case .invalidUIElement:
            records[cgWindowID]?.items[item] = .failed
            records[cgWindowID]?.isDead = true
        default:
            records[cgWindowID]?.items[item] = .failed
        }
    }

    /// 새 실패는 대기 시간을 늘리고 시간 예산만 소진한 재시도는 즉시 재개 가능 상태로 유지.
    /// 매 시도에 최소 한 번 호출하므로 시간 예산에 막혀도 남은 항목 처리 가능.
    mutating func finishAttempt(cgWindowID: CGWindowID, now: TimeInterval, sawFailure: Bool) {
        guard var record = records[cgWindowID] else { return }
        if record.isDead || Self.isCovered(record) {
            record.step = 0
            record.retryAt = now
        } else if sawFailure {
            let delays = Self.backoff
            record.retryAt = now + delays[min(record.step, delays.count - 1)]
            record.step += 1
        } else {
            record.retryAt = now
        }
        records[cgWindowID] = record
    }

    /// 현재 요소의 파괴 알림만 등록부에서 제거해 늦게 도착한 이전 요소 알림으로부터 새 구독 보호.
    mutating func noteDestroyed(element: Element) -> (cgWindowID: CGWindowID, removedInstanceID: UInt64?)? {
        guard let cgWindowID = cgIDByElement.removeValue(forKey: element) else { return nil }
        guard let record = records[cgWindowID], record.element == element else {
            return (cgWindowID, nil)
        }
        records.removeValue(forKey: cgWindowID)
        return (cgWindowID, record.instanceID)
    }

    /// 유지 집합에서 빠진 CG ID의 정방향·역방향 기록을 함께 제거하고 제거된 구독 ID 반환.
    mutating func retain(keep: Set<CGWindowID>) -> [(cgWindowID: CGWindowID, instanceID: UInt64)] {
        var dropped: [(cgWindowID: CGWindowID, instanceID: UInt64)] = []
        for (cgWindowID, record) in records where !keep.contains(cgWindowID) {
            dropped.append((cgWindowID, record.instanceID))
            records.removeValue(forKey: cgWindowID)
            cgIDByElement.removeValue(forKey: record.element)
        }
        return dropped.sorted { $0.cgWindowID < $1.cgWindowID }
    }

    /// 관측자 종료 시 CG ID와 요소 조회 기록을 함께 비움.
    mutating func removeAll() {
        records.removeAll()
        cgIDByElement.removeAll()
    }

    /// 살아 있는 요소의 모든 알림이 성공 또는 미지원으로 확정되었을 때만 등록 완료.
    private static func isCovered(_ record: Record) -> Bool {
        !record.isDead && record.items.values.allSatisfy { $0 == .done || $0 == .unsupported }
    }
}

/// 등록 시도의 다음 알림을 호출·생략·중단할지 결정하는 시간 예산 규칙.
enum WindowSubscriptionAttemptPolicy {
    enum Step: Equatable {
        case send
        case skip
        case stop(WindowSubscriptionStop?)
    }

    /// 최초·갱신은 시간 초과에도 핵심 두 알림을 시도하고 나머지는 재시도로 보류.
    /// 재시도는 첫 시간 초과에 중단하며 첫 호출 이후 경과 시간이 예산을 넘으면 추가 호출 중단.
    static func step(
        item: WindowSubscriptionItem,
        index: Int,
        sawTimeout: Bool,
        elapsed: TimeInterval,
        timeLimit: TimeInterval?
    ) -> Step {
        if let timeLimit {
            if sawTimeout { return .stop(nil) }
            if index > 0, elapsed > timeLimit { return .stop(.retryTimeLimit) }
            return .send
        }
        if sawTimeout, !item.isCritical { return .skip }
        return .send
    }
}

/// 세션 전체에서 구독 인스턴스 확인과 진단에 사용하는 증가 ID.
final class WindowSubscriptionInstanceIDs {
    private var last: UInt64 = 0

    init() {}

    func next() -> UInt64 {
        last &+= 1
        return last
    }
}

/// 현재 요소로 슬롯을 배치하며 수집한 재시도 후보. 조정 안에서는 실행하지 않고 메인 턴 이후 최대 한 개 실행.
struct WindowSubscriptionRetryCandidate<Element: Hashable>: Equatable {
    let pid: pid_t
    let cgWindowID: CGWindowID
    let element: Element
    let retryAt: TimeInterval
}

enum WindowSubscriptionRetryScheduler {
    /// 전체 PID에서 가장 이른 재시도부터 선택하고 사라진 관측자·교체된 요소·완료한 구독은 제외.
    /// 고정된 슬롯 순서 대신 기한을 사용해 계속 실패하는 한 창이 실행 기회를 독점하지 않도록 처리.
    static func pick<Element>(
        _ candidates: [WindowSubscriptionRetryCandidate<Element>],
        isValid: (WindowSubscriptionRetryCandidate<Element>) -> Bool
    ) -> (picked: WindowSubscriptionRetryCandidate<Element>?, skippedInvalid: Int) {
        let ordered = candidates.sorted {
            if $0.retryAt != $1.retryAt { return $0.retryAt < $1.retryAt }
            if $0.pid != $1.pid { return $0.pid < $1.pid }
            return $0.cgWindowID < $1.cgWindowID
        }
        var skipped = 0
        for candidate in ordered {
            if isValid(candidate) { return (candidate, skipped) }
            skipped += 1
        }
        return (nil, skipped)
    }
}
