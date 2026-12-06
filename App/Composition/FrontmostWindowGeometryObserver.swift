import AppKit
@preconcurrency import ApplicationServices
import Foundation

/// 전면 앱의 포커스 창만 기하 변경 관찰. 포커스 창을 찾는 AX 읽기는 백그라운드에서 실행.
@MainActor
final class FrontmostWindowGeometryObserver {
    enum Event {
        case focusedWindowChanged
        case windowCreated
        case geometryChanged
        case windowDestroyed
    }

    /// AX 참조를 작업 종료까지 유지하고 알림 등록·해제는 전용 직렬 큐에서만 수행.
    /// 콜백 포인터는 큐에서 역참조하지 않으며 실행 루프 연결·해제는 메인 액터에서 관리.
    private struct AXNotificationTarget: @unchecked Sendable {
        let observer: AXObserver
        let element: AXUIElement
        let refcon: UnsafeMutableRawPointer?
    }

    var onEvent: ((Event) -> Void)?

    private var observer: AXObserver?
    private var appElement: AXUIElement?
    private var focusedElement: AXUIElement?
    private var activePID: pid_t?
    private var observationGeneration: UInt64 = 0
    private var refreshTask: Task<Void, Never>?
    private var needsTrailingRefresh = false

    /// 알림 등록·해제의 동기 IPC를 직렬 큐로 이동해 메인 스레드의 300~400ms 대기 방지.
    /// 이전 창 해제 후 새 창 등록 순서 유지. 관찰자·실행 루프·상태 관리는 메인 액터에서 수행.
    /// 늦은 등록은 창 위치 조정의 활성화 조회와 1초 유휴 조회로 보완.
    nonisolated private static let registrationQueue = DispatchQueue(
        label: "\(TaskbarIdentity.bundleID).frontmost-ax-registration"
    )

    deinit {
        MainActor.assumeIsolated { stop() }
    }

    func start(pid: pid_t?) {
        activate(pid: pid)
    }

    /// 같은 앱은 포커스만 재조회하고, 앱이 바뀌면 이전 관찰자를 버리고 새 세대로 연결.
    func activate(pid: pid_t?) {
        if activePID == pid, observer != nil {
            requestFocusedRefresh()
            return
        }

        stopObservation()
        activePID = pid
        observationGeneration &+= 1
        guard let pid else { return }

        var newObserver: AXObserver?
        guard AXObserverCreate(pid, Self.callback, &newObserver) == .success,
            let newObserver
        else { return }

        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.1)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // 알림 등록보다 메인 실행 루프 연결을 먼저 완료해 도착한 콜백 수신 보장.
        CFRunLoopAddSource(
            CFRunLoopGetMain(),
            AXObserverGetRunLoopSource(newObserver),
            .commonModes
        )
        let target = AXNotificationTarget(observer: newObserver, element: app, refcon: refcon)
        Self.registrationQueue.async {
            AXObserverAddNotification(
                target.observer,
                target.element,
                kAXFocusedWindowChangedNotification as CFString,
                target.refcon
            )
            AXObserverAddNotification(
                target.observer,
                target.element,
                kAXWindowCreatedNotification as CFString,
                target.refcon
            )
        }
        observer = newObserver
        appElement = app
        requestFocusedRefresh()
    }

    /// 조회 취소·세대 변경·관찰자 해제로 이후 이벤트 발행 중단.
    func stop() {
        activePID = nil
        observationGeneration &+= 1
        refreshTask?.cancel()
        refreshTask = nil
        needsTrailingRefresh = false
        stopObservation()
        onEvent = nil
    }

    private func stopObservation() {
        // 실행 루프 연결과 관찰자를 해제해 전체 알림 정리. 이전 앱과 동기 IPC를 수행하지 않음.
        if let observer {
            CFRunLoopRemoveSource(
                CFRunLoopGetMain(),
                AXObserverGetRunLoopSource(observer),
                .commonModes
            )
        }
        observer = nil
        appElement = nil
        focusedElement = nil
    }

    /// 진행 중인 조회가 있으면 후속 요청 하나로 합쳐 중복 AX 조회 방지.
    private func requestFocusedRefresh() {
        guard let pid = activePID else { return }
        guard refreshTask == nil else {
            needsTrailingRefresh = true
            return
        }

        let generation = observationGeneration
        refreshTask = Task.detached { [weak self] in
            let element = Self.readFocusedWindow(pid: pid)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.finishFocusedRefresh(
                    element,
                    pid: pid,
                    generation: generation
                )
            }
        }
    }

    /// 현재 PID와 세대가 일치하는 결과만 반영하고 대기 중인 후속 조회 처리.
    private func finishFocusedRefresh(
        _ element: AXUIElement?,
        pid: pid_t,
        generation: UInt64
    ) {
        refreshTask = nil
        guard activePID == pid, observationGeneration == generation else {
            if needsTrailingRefresh {
                needsTrailingRefresh = false
                requestFocusedRefresh()
            }
            return
        }

        if let element {
            registerFocusedElement(element)
            // 창 생성·활성화 직후에는 읽기가 늦을 수 있으므로 포커스 창 연결 후 한 번 더 조회 요청.
            onEvent?(.focusedWindowChanged)
        } else {
            unregisterFocusedElement(observer: observer)
        }

        if needsTrailingRefresh {
            needsTrailingRefresh = false
            requestFocusedRefresh()
        }
    }

    /// 같은 AX 요소의 중복 등록을 피하고 이전 요소 해제 뒤 새 요소 구독.
    private func registerFocusedElement(_ element: AXUIElement) {
        guard let observer else { return }
        if let focusedElement, CFEqual(focusedElement, element) { return }

        unregisterFocusedElement(observer: observer)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // 창 이동·크기 변경·소멸 알림 등록을 직렬 백그라운드 큐로 전달.
        let target = AXNotificationTarget(observer: observer, element: element, refcon: refcon)
        Self.registrationQueue.async {
            AXObserverAddNotification(
                target.observer,
                target.element,
                kAXWindowMovedNotification as CFString,
                target.refcon
            )
            AXObserverAddNotification(
                target.observer,
                target.element,
                kAXWindowResizedNotification as CFString,
                target.refcon
            )
            AXObserverAddNotification(
                target.observer,
                target.element,
                kAXUIElementDestroyedNotification as CFString,
                target.refcon
            )
        }
        focusedElement = element
    }

    private func unregisterFocusedElement(observer: AXObserver?) {
        guard let observer, let focusedElement else {
            self.focusedElement = nil
            return
        }
        // 현재 속성이 바뀌어도 이전 요소를 해제하도록 대상 요소를 값으로 캡처.
        let target = AXNotificationTarget(observer: observer, element: focusedElement, refcon: nil)
        Self.registrationQueue.async {
            AXObserverRemoveNotification(
                target.observer,
                target.element,
                kAXWindowMovedNotification as CFString
            )
            AXObserverRemoveNotification(
                target.observer,
                target.element,
                kAXWindowResizedNotification as CFString
            )
            AXObserverRemoveNotification(
                target.observer,
                target.element,
                kAXUIElementDestroyedNotification as CFString
            )
        }
        self.focusedElement = nil
    }

    /// 포커스·생성·소멸은 대상 창 재조회, 이동·크기 변경은 기하 갱신 이벤트로 전달.
    private func handleNotification(_ notification: CFString) {
        let name = notification as String
        if name == (kAXFocusedWindowChangedNotification as String) {
            onEvent?(.focusedWindowChanged)
            requestFocusedRefresh()
        } else if name == (kAXWindowCreatedNotification as String) {
            onEvent?(.windowCreated)
            requestFocusedRefresh()
        } else if name == (kAXWindowMovedNotification as String)
            || name == (kAXWindowResizedNotification as String)
        {
            onEvent?(.geometryChanged)
        } else if name == (kAXUIElementDestroyedNotification as String) {
            onEvent?(.windowDestroyed)
            unregisterFocusedElement(observer: observer)
            requestFocusedRefresh()
        }
    }

    /// 0.1초 메시지 제한으로 포커스 창을 읽고 유효한 AXUIElement만 반환.
    nonisolated private static func readFocusedWindow(pid: pid_t) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.1)
        var value: CFTypeRef?
        guard
            AXUIElementCopyAttributeValue(
                app,
                kAXFocusedWindowAttribute as CFString,
                &value
            ) == .success,
            let value,
            // 다른 앱이 잘못된 CF 타입을 반환해도 강제 변환으로 종료되지 않도록 타입 먼저 확인.
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return nil }
        return (value as! AXUIElement)
    }

    private static let callback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        let monitor = Unmanaged<FrontmostWindowGeometryObserver>
            .fromOpaque(refcon)
            .takeUnretainedValue()
        MainActor.assumeIsolated {
            monitor.handleNotification(notification)
        }
    }
}
