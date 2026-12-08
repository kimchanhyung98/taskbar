import ApplicationServices
import Foundation

struct AXElementKey: Hashable {
    let e: AXUIElement
    static func == (l: AXElementKey, r: AXElementKey) -> Bool { CFEqual(l.e, r.e) }
    func hash(into h: inout Hasher) { h.combine(CFHash(e)) }
}

@MainActor
final class AppWindowObserver {
    let pid: pid_t
    private var observer: AXObserver?
    /// cgWindowID와 AX 요소를 함께 식별하는 창별 알림 구독 기록.
    private var subscriptions = WindowSubscriptionLedger<AXElementKey>(instanceIDs: AppWindowObserver.instanceIDs)
    private static let instanceIDs = WindowSubscriptionInstanceIDs()
    private let clock: () -> TimeInterval

    /// AXObserver 생성 성공 여부. 관측기가 없는 PID는 주기 조회를 생략하지 않음.
    var isActive: Bool { observer != nil }

    var onWindowCreated: ((pid_t) -> Void)?
    var onWindowDestroyed: ((pid_t, CGWindowID) -> Void)?
    var onWindowMinimized: ((pid_t, CGWindowID) -> Void)?
    var onWindowDeminiaturized: ((pid_t, CGWindowID) -> Void)?
    var onFocusedWindowChanged: ((pid_t) -> Void)?
    var onTitleChanged: ((pid_t, CGWindowID) -> Void)?
    /// 파괴 알림에 대응한 구독의 진단 콜백.
    /// 교체 전 요소의 알림으로 최신 구독을 유지했으면 removedInstanceID는 nil.
    var onSubscriptionDestroyNotified: ((pid_t, CGWindowID, UInt64?) -> Void)?

    enum Registration {
        case none
        case attempted(WindowSubscriptionAttemptReport)
        case retryDue(WindowSubscriptionRetryCandidate<AXElementKey>)
    }

    /// 재시도 한 번의 실제 시간 예산. 첫 호출 이후 각 AX 호출 전에 확인.
    static let retryTimeLimit: TimeInterval = 0.05

    private static let dropsDestroyNotifications = DebugSwitch.simulateNoDestroy.isEnabled()

    init(pid: pid_t, clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.pid = pid
        self.clock = clock
    }

    deinit {
        MainActor.assumeIsolated { stop() }
    }

    /// 접근성 권한이 있을 때 앱별 AX 관측기를 만들고 메인 run loop에 등록.
    func start() {
        guard observer == nil, AXIsProcessTrusted() else { return }

        var obs: AXObserver?
        let result = AXObserverCreate(pid, appWindowObserverCallback, &obs)
        guard result == .success, let obs else { return }

        let appElement = AXUIElementCreateApplication(pid)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        AXObserverAddNotification(obs, appElement, kAXWindowCreatedNotification as CFString, selfPtr)
        AXObserverAddNotification(obs, appElement, kAXFocusedWindowChangedNotification as CFString, selfPtr)

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
    }

    /// run loop 관측을 해제하고 창별 구독 기록 정리.
    func stop() {
        if let obs = observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
            observer = nil
        }
        subscriptions.removeAll()
    }

    /// 창의 AX 요소가 바뀌면 구독 갱신. 유지되는 좌석도 매번 호출하여 숨김·재표시 후 알림 복구.
    /// 초기·갱신은 즉시 실행하고 재시도는 performRetry에서 실행할 후보만 반환.
    func registerWindow(_ element: AXUIElement, cgWindowID: CGWindowID) -> Registration {
        guard let obs = observer else { return .none }
        let key = AXElementKey(e: element)
        let now = clock()
        guard let kind = subscriptions.attemptKind(cgWindowID: cgWindowID, element: key, now: now) else {
            return .none
        }
        if kind == .retry {
            let retryAt = subscriptions.record(for: cgWindowID)?.retryAt ?? now
            return .retryDue(
                WindowSubscriptionRetryCandidate(
                    pid: pid,
                    cgWindowID: cgWindowID,
                    element: key,
                    retryAt: retryAt
                )
            )
        }
        return .attempted(perform(obs, key: key, cgWindowID: cgWindowID, kind: kind, timeLimit: nil))
    }

    /// 후보의 PID·요소·재시도 기한이 현재 구독과 일치하는지 확인.
    func isRetryValid(_ candidate: WindowSubscriptionRetryCandidate<AXElementKey>) -> Bool {
        guard observer != nil, candidate.pid == pid else { return false }
        return subscriptions.attemptKind(
            cgWindowID: candidate.cgWindowID,
            element: candidate.element,
            now: clock()
        ) == .retry
    }

    /// 유효한 구독 재시도를 한 번 실행하고 시간 예산 적용.
    func performRetry(_ candidate: WindowSubscriptionRetryCandidate<AXElementKey>) -> WindowSubscriptionAttemptReport? {
        guard let obs = observer, isRetryValid(candidate) else { return nil }
        return perform(
            obs,
            key: candidate.element,
            cgWindowID: candidate.cgWindowID,
            kind: .retry,
            timeLimit: Self.retryTimeLimit
        )
    }

    func isCovered(cgWindowID: CGWindowID) -> Bool {
        subscriptions.isCovered(cgWindowID: cgWindowID)
    }

    /// 누락 확인에 사용하는 현재 구독 요소와 구독 인스턴스. 구독 이력이 없으면 nil.
    func subscribedElement(cgWindowID: CGWindowID) -> (element: AXUIElement, instanceID: UInt64)? {
        subscriptions.record(for: cgWindowID).map { ($0.element.e, $0.instanceID) }
    }

    /// 유지 대상 밖의 창 구독을 제거하고 진단용 식별자 반환.
    func retainSubscriptions(keep: Set<CGWindowID>) -> [(cgWindowID: CGWindowID, instanceID: UInt64)] {
        subscriptions.retain(keep: keep)
    }

    /// 알림별 구독을 시도하고 요소 소멸·시간 초과 시 남은 요청 중단.
    private func perform(
        _ obs: AXObserver,
        key: AXElementKey,
        cgWindowID: CGWindowID,
        kind: WindowSubscriptionAttemptKind,
        timeLimit: TimeInterval?
    ) -> WindowSubscriptionAttemptReport {
        let start = clock()
        let begun = subscriptions.beginAttempt(cgWindowID: cgWindowID, element: key, kind: kind, now: start)
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()
        var results: [WindowSubscriptionItem: AXError] = [:]
        var sawTimeout = false
        var sawFailure = false
        var stop: WindowSubscriptionStop = .completed
        attempt: for (index, item) in begun.items.enumerated() {
            switch WindowSubscriptionAttemptPolicy.step(
                item: item,
                index: index,
                sawTimeout: sawTimeout,
                elapsed: clock() - start,
                timeLimit: timeLimit
            ) {
            case .send: break
            case .skip: continue attempt
            case .stop(let reason):
                if let reason { stop = reason }
                break attempt
            }
            let result = AXObserverAddNotification(obs, key.e, item.notificationName, selfPtr)
            results[item] = result
            subscriptions.record(cgWindowID: cgWindowID, item: item, result: result)
            if result == .invalidUIElement {
                stop = .dead
                break attempt
            }
            if result == .cannotComplete { sawTimeout = true }
            switch result {
            case .success, .notificationAlreadyRegistered, .notificationUnsupported: break
            default: sawFailure = true
            }
        }
        if stop == .completed, sawTimeout { stop = .timeoutSkippedRest }
        let end = clock()
        subscriptions.finishAttempt(cgWindowID: cgWindowID, now: end, sawFailure: sawFailure)
        return WindowSubscriptionAttemptReport(
            pid: pid,
            cgWindowID: cgWindowID,
            kind: kind,
            instanceID: begun.instanceID,
            previousInstanceID: begun.previousInstanceID,
            results: results,
            stop: stop,
            covered: subscriptions.isCovered(cgWindowID: cgWindowID),
            durationMs: (end - start) * 1_000
        )
    }

    /// AX 알림을 창 ID에 연결하여 좌석 추적 콜백으로 전달.
    fileprivate func handleNotification(element: AXUIElement, notification: CFString) {
        let notifStr = notification as String
        if notifStr == (kAXWindowCreatedNotification as String) {
            onWindowCreated?(pid)
        } else if notifStr == (kAXFocusedWindowChangedNotification as String) {
            onFocusedWindowChanged?(pid)
        } else if notifStr == (kAXUIElementDestroyedNotification as String) {
            if Self.dropsDestroyNotifications { return }
            // 파괴된 요소는 창 ID 조회가 실패하므로 구독 기록에서 ID 확인.
            if let hit = subscriptions.noteDestroyed(element: AXElementKey(e: element)) {
                onSubscriptionDestroyNotified?(pid, hit.cgWindowID, hit.removedInstanceID)
                onWindowDestroyed?(pid, hit.cgWindowID)
            }
        } else if notifStr == (kAXWindowMiniaturizedNotification as String) {
            // 최소화 알림을 놓치면 누락 확인이 창을 오판할 수 있어 구독 기록에서도 ID 확인.
            if let cgID = AXWindowReader.cgWindowID(for: element)
                ?? subscriptions.cgWindowID(forElement: AXElementKey(e: element))
            {
                onWindowMinimized?(pid, cgID)
            }
        } else if notifStr == (kAXWindowDeminiaturizedNotification as String) {
            if let cgID = AXWindowReader.cgWindowID(for: element)
                ?? subscriptions.cgWindowID(forElement: AXElementKey(e: element))
            {
                onWindowDeminiaturized?(pid, cgID)
            }
        } else if notifStr == (kAXTitleChangedNotification as String) {
            if let cgID = AXWindowReader.cgWindowID(for: element)
                ?? subscriptions.cgWindowID(forElement: AXElementKey(e: element))
            {
                onTitleChanged?(pid, cgID)
            }
        }
    }
}

/// 창 알림 구독 시도 한 번의 진단 결과.
struct WindowSubscriptionAttemptReport {
    let pid: pid_t
    let cgWindowID: CGWindowID
    let kind: WindowSubscriptionAttemptKind
    let instanceID: UInt64
    let previousInstanceID: UInt64?
    let results: [WindowSubscriptionItem: AXError]
    let stop: WindowSubscriptionStop
    let covered: Bool
    let durationMs: Double
}

extension WindowSubscriptionItem {
    fileprivate var notificationName: CFString {
        switch self {
        case .destroyed: return kAXUIElementDestroyedNotification as CFString
        case .miniaturized: return kAXWindowMiniaturizedNotification as CFString
        case .deminiaturized: return kAXWindowDeminiaturizedNotification as CFString
        case .titleChanged: return kAXTitleChangedNotification as CFString
        }
    }
}

private let appWindowObserverCallback: AXObserverCallback = { _, element, notification, refcon in
    guard let refcon else { return }
    let obs = Unmanaged<AppWindowObserver>.fromOpaque(refcon).takeUnretainedValue()
    let notif = notification
    let el = element
    DispatchQueue.main.async { [weak obs] in
        MainActor.assumeIsolated {
            obs?.handleNotification(element: el, notification: notif)
        }
    }
}
