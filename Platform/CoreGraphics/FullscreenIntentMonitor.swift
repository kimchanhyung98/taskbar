import AppKit
import ApplicationServices
import Foundation
import OSLog
import os.lock

/// SkyLight의 화면별 Space 배치 조회. 화면 순서가 아닌 UUID로 대응.
/// 비공개 심볼이 없으면 조회 실패로 반환하고 호출자의 기존 표시 정책 유지.
enum ManagedSpaceLayoutReader {
    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias CopySpacesFn = @convention(c) (Int32) -> Unmanaged<CFArray>?

    private static let symbols: (cid: Int32, copy: CopySpacesFn)? = {
        guard
            let handle = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
                RTLD_LAZY
            ),
            let cidSym = dlsym(handle, "SLSMainConnectionID"),
            let copySym = dlsym(handle, "SLSCopyManagedDisplaySpaces")
        else { return nil }
        let cid = unsafeBitCast(cidSym, to: MainConnectionIDFn.self)()
        return (cid, unsafeBitCast(copySym, to: CopySpacesFn.self))
    }()

    /// 고정 화면 선택과 같은 방식으로 NSScreen의 UUID 조회.
    static func displayUUIDString(for screen: NSScreen) -> String? {
        guard
            let number = screen.deviceDescription[
                NSDeviceDescriptionKey("NSScreenNumber")
            ] as? NSNumber
        else { return nil }
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(CGDirectDisplayID(number.uint32Value))
        else { return nil }
        return CFUUIDCreateString(nil, uuid.takeRetainedValue()) as String?
    }

    /// 지정 UUID의 Space 순서와 현재 Space 조회. 식별할 수 없는 화면은 nil 반환.
    static func layout(forDisplayUUID uuid: String) -> SpaceLayoutSnapshot? {
        guard let symbols,
            let displays = symbols.copy(symbols.cid)?.takeRetainedValue() as? [[String: Any]]
        else { return nil }
        for display in displays {
            guard display["Display Identifier"] as? String == uuid,
                let spaces = display["Spaces"] as? [[String: Any]],
                let current = display["Current Space"] as? [String: Any],
                let currentID = spaceID(current)
            else { continue }
            var ordered: [Int] = []
            var fullscreen: Set<Int> = []
            for space in spaces {
                guard let id = spaceID(space) else { continue }
                ordered.append(id)
                if space["type"] as? Int == SpaceLayoutSnapshot.fullscreenSpaceType {
                    fullscreen.insert(id)
                }
            }
            guard !ordered.isEmpty else { return nil }
            return SpaceLayoutSnapshot(
                orderedSpaceIDs: ordered,
                fullscreenSpaceIDs: fullscreen,
                currentSpaceID: currentID
            )
        }
        return nil
    }

    /// 연결 UUID에 현재 Space를 대응. 화면 간 Space 공유 모드의 단일 항목은 모든 연결 화면에 적용.
    static func currentSpaceIDsByDisplay(connectedUUIDs: Set<String>, separateSpaces: Bool) -> [String: Int] {
        guard let symbols,
            let displays = symbols.copy(symbols.cid)?.takeRetainedValue() as? [[String: Any]]
        else { return [:] }
        var result: [String: Int] = [:]
        for display in displays {
            guard let current = display["Current Space"] as? [String: Any], let id = spaceID(current) else { continue }
            let identifier = display["Display Identifier"] as? String
            if displays.count == 1 && (!separateSpaces || (identifier == "Main" && connectedUUIDs.count == 1)) {
                return Dictionary(uniqueKeysWithValues: connectedUUIDs.map { ($0, id) })
            }
            if let identifier, connectedUUIDs.contains(identifier) { result[identifier] = id }
        }
        return result
    }

    private static func spaceID(_ dict: [String: Any]) -> Int? {
        (dict["ManagedSpaceID"] as? Int) ?? (dict["id64"] as? Int)
    }
}

/// 창의 실제 Space 소속을 읽어 패널 배치 결과 확인. `collectionBehavior` 지정만으로 성공 판단 금지.
/// 선택자 `0x7`로 일반 Space 소속 조회. 별도 오버레이 Space는 전용 호스트의 `0xF` 조회 사용.
enum WindowSpaceMembershipReader {
    private typealias MainConnectionIDFn = @convention(c) () -> Int32
    private typealias CopySpacesForWindowsFn = @convention(c) (Int32, Int32, CFArray) -> Unmanaged<CFArray>?

    private static let symbols: (cid: Int32, copy: CopySpacesForWindowsFn)? = {
        guard
            let handle = dlopen(
                "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight",
                RTLD_LAZY
            ),
            let cidSym = dlsym(handle, "SLSMainConnectionID"),
            let copySym = dlsym(handle, "SLSCopySpacesForWindows")
        else { return nil }
        let cid = unsafeBitCast(cidSym, to: MainConnectionIDFn.self)()
        return (cid, unsafeBitCast(copySym, to: CopySpacesForWindowsFn.self))
    }()

    /// 심볼 부재나 조회 실패는 nil로 반환. 빈 소속으로 간주해 불필요한 복구를 시작하지 않도록 구분.
    static func spaceIDs(forWindowNumber windowNumber: Int) -> [Int]? {
        guard windowNumber > 0, let symbols else { return nil }
        guard
            let raw = symbols.copy(
                symbols.cid,
                0x7,
                [NSNumber(value: windowNumber)] as CFArray
            )?.takeRetainedValue() as? [NSNumber]
        else { return nil }
        return raw.map(\.intValue)
    }
}

/// 이벤트 스레드와 메인 스레드가 공유하는 읽기 스냅샷을 잠금으로 보호.
private final class FullscreenIntentAtomicState {
    private var lock = os_unfair_lock_s()
    private var snapshot: FullscreenIntentSnapshot?
    private var spaceLayouts: SpaceLayoutDirectory?
    private var naturalScrolling = true
    private var tapEnabled = false

    func currentSnapshot() -> FullscreenIntentSnapshot? {
        withLock { tapEnabled ? snapshot : nil }
    }

    /// 인접 전체 화면 Space가 없으면 nil 반환. 이벤트 스레드의 불필요한 NSEvent 변환 생략.
    func currentSpaceContext() -> (layouts: SpaceLayoutDirectory, naturalScrolling: Bool)? {
        withLock {
            guard tapEnabled, let spaceLayouts, spaceLayouts.hasAnyFullscreenNeighbor else {
                return nil
            }
            return (spaceLayouts, naturalScrolling)
        }
    }

    func replaceSpaceLayout(_ value: SpaceLayoutDirectory?, naturalScrolling: Bool) {
        withLock {
            spaceLayouts = value
            self.naturalScrolling = naturalScrolling
        }
    }

    func replaceSnapshot(_ value: FullscreenIntentSnapshot?) {
        withLock { snapshot = value }
    }

    func updatePanelScreens(_ frames: [CGRect]) {
        withLock {
            guard let current = snapshot else { return }
            snapshot = FullscreenIntentSnapshot(
                generation: current.generation,
                pid: current.pid,
                focusedWindowID: current.focusedWindowID,
                buttonFrame: current.buttonFrame,
                windowFrame: current.windowFrame,
                screenCGFrame: current.screenCGFrame,
                panelScreenCGFrames: frames,
                isFullscreen: current.isFullscreen,
                buttonEnabled: current.buttonEnabled
            )
        }
    }

    func setTapEnabled(_ enabled: Bool) {
        withLock { tapEnabled = enabled }
    }

    private func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return body()
    }
}

private final class FullscreenIntentEventBridge {
    private static let handoffTimeout: DispatchTimeInterval = .milliseconds(150)

    /// CGEventType에 이름이 없는 손짓 이벤트를 원시 값으로 구독.
    /// rotate 18, beginGesture 19, endGesture 20, gesture 29, magnify 30, swipe 31, smartMagnify 32.
    static let gestureEventRawValues: [UInt32] = [18, 19, 20, 29, 30, 31, 32]
    private static let gestureEventTypes = Set(gestureEventRawValues)

    private let state: FullscreenIntentAtomicState
    private let logger: Logger
    private let onIntent: (FullscreenIntentRequest) -> Void
    private let onSpaceSwitchIntent: (SpaceSwitchDirection, _ displayUUID: String) -> Void
    private let onGestureSample: (CGEvent) -> Void
    private let spaceSwitchEnabled: Bool
    private var gestureHopLock = os_unfair_lock_s()
    private var gestureHopInFlight = false
    /// 진단 모드에서 손짓 60개마다 처리 결과 집계. 이벤트별 로그로 입력 스레드가 지연되는 상황 방지.
    private static let traceEnabled =
        DebugSwitch.spaceIntentTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    private var gestureSeen: UInt64 = 0
    private var traceCounts: [String: Int] = [:]

    private func trace(_ outcome: String) {
        guard Self.traceEnabled else { return }
        traceCounts[outcome, default: 0] += 1
        guard gestureSeen % 60 == 0 else { return }
        let summary = traceCounts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }
            .joined(separator: " ")
        logger.notice("[space-trace] seen=\(self.gestureSeen, privacy: .public) \(summary, privacy: .public)")
    }

    init(
        state: FullscreenIntentAtomicState,
        logger: Logger,
        spaceSwitchEnabled: Bool,
        onIntent: @escaping (FullscreenIntentRequest) -> Void,
        onSpaceSwitchIntent: @escaping (SpaceSwitchDirection, _ displayUUID: String) -> Void,
        onGestureSample: @escaping (CGEvent) -> Void
    ) {
        self.state = state
        self.logger = logger
        self.spaceSwitchEnabled = spaceSwitchEnabled
        self.onIntent = onIntent
        self.onSpaceSwitchIntent = onSpaceSwitchIntent
        self.onGestureSample = onGestureSample
    }

    /// 원래 이벤트를 바꾸지 않고 전체 화면 버튼·단축키·Space 전환 의도만 선별.
    func handle(type: CGEventType, event: CGEvent) {
        let request: FullscreenIntentRequest?
        switch type {
        case .leftMouseDown:
            request = FullscreenIntentDecision.greenButtonRequest(
                location: event.location,
                flags: event.flags,
                snapshot: state.currentSnapshot()
            )
        case .keyDown:
            let keyCode = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
            let isRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            // Space 전환은 AX 스냅샷 없이도 판정 가능하므로 앱의 전체 화면 단축키보다 먼저 검사.
            if spaceSwitchEnabled,
                let direction = FullscreenSpaceSwitchDecision.arrowDirection(
                    keyCode: keyCode,
                    flags: event.flags,
                    isRepeat: isRepeat
                )
            {
                handleSpaceSwitch(direction: direction, label: "arrow")
                return
            }
            request = FullscreenIntentDecision.shortcutRequest(
                keyCode: keyCode,
                flags: event.flags,
                isRepeat: isRepeat,
                snapshot: state.currentSnapshot()
            )
        default:
            if spaceSwitchEnabled, Self.gestureEventTypes.contains(type.rawValue) {
                handleGesture(event)
            }
            request = nil
        }
        guard let request else { return }
        performHandoff(label: request.source.rawValue, pid: request.pid) { [weak self] in
            self?.onIntent(request)
        }
    }

    /// 손짓 이벤트를 복사해 메인 스레드로 전달하고 대기 중인 전달은 하나로 병합.
    /// 터치 정보는 메인 스레드에서 새 NSEvent로 변환해야 읽을 수 있으므로 이벤트 스레드에서 변환 금지.
    private func handleGesture(_ event: CGEvent) {
        gestureSeen &+= 1
        guard state.currentSpaceContext() != nil else {
            trace("no-space-context")
            return
        }
        var shouldHop = false
        os_unfair_lock_lock(&gestureHopLock)
        if !gestureHopInFlight {
            gestureHopInFlight = true
            shouldHop = true
        }
        os_unfair_lock_unlock(&gestureHopLock)
        guard shouldHop else {
            trace("coalesced")
            return
        }
        guard let copy = event.copy() else {
            finishGestureHop()
            return
        }
        trace("hop")
        onGestureSample(copy)
    }

    func finishGestureHop() {
        os_unfair_lock_lock(&gestureHopLock)
        gestureHopInFlight = false
        os_unfair_lock_unlock(&gestureHopLock)
    }

    private func handleSpaceSwitch(direction: SpaceSwitchDirection, label: String) {
        // 이벤트 스레드에서는 후보 유무만 확인. 대상 화면은 메인 스레드의 포인터 위치로 선택.
        guard let context = state.currentSpaceContext(),
            !context.layouts.displays(withFullscreenNeighbor: direction).isEmpty
        else {
            return
        }
        performHandoff(label: label, pid: nil) { [weak self] in
            guard let self else { return }
            let target = self.state.currentSpaceContext()?.layouts
                .arrowTarget(direction, mouseLocation: NSEvent.mouseLocation)
            guard let target else { return }
            self.onSpaceSwitchIntent(direction, target.displayUUID)
        }
    }

    /// 패널 숨김이 끝난 뒤 원래 입력을 보내도록 메인 스레드 작업을 최대 150ms 대기.
    /// 제한 시간 안에 시작하지 못한 작업은 취소하여 늦은 숨김 방지. 입력 이벤트는 그대로 전달.
    private func performHandoff(label: String, pid: pid_t?, _ body: @escaping () -> Void) {
        let gate = FullscreenIntentHandoffGate()
        let completion = DispatchSemaphore(value: 0)
        DispatchQueue.main.async {
            guard gate.beginExecution() else {
                completion.signal()
                return
            }
            body()
            gate.complete()
            completion.signal()
        }

        if completion.wait(timeout: .now() + Self.handoffTimeout) == .timedOut {
            let cancelled = gate.cancelIfPending()
            logger.error(
                "handoff-timeout source=\(label, privacy: .public) pid=\(pid ?? -1, privacy: .public) cancelled=\(cancelled, privacy: .public)"
            )
        }
    }
}

/// 전용 실행 루프에서 이벤트 탭을 소유하고 종료·복구 상태를 잠금으로 조정.
private final class FullscreenIntentEventTapThread {
    private let logger: Logger
    private let bridge: FullscreenIntentEventBridge
    private let atomicState: FullscreenIntentAtomicState
    private var lifecycleLock = os_unfair_lock_s()
    private var recoveryLock = os_unfair_lock_s()
    private var recoveryPolicy = FullscreenEventTapRecoveryPolicy()
    private var thread: Thread?
    private var runLoop: CFRunLoop?
    private var tap: CFMachPort?
    private var stopping = false
    private let finished = DispatchSemaphore(value: 0)

    init(
        logger: Logger,
        bridge: FullscreenIntentEventBridge,
        atomicState: FullscreenIntentAtomicState
    ) {
        self.logger = logger
        self.bridge = bridge
        self.atomicState = atomicState
    }

    /// 한 개의 입력 스레드만 시작하고 실행 루프가 준비되기 전 종료 요청도 잠금으로 전달.
    func start() {
        withLifecycleLock {
            guard thread == nil else { return }
            stopping = false
            let thread = Thread { [weak self] in self?.run() }
            thread.name = "\(TaskbarIdentity.bundleID).fullscreen-intent-tap"
            thread.qualityOfService = .userInteractive
            self.thread = thread
            thread.start()
        }
    }

    /// 입력 판정을 먼저 차단한 뒤 이벤트 탭 실행 루프 종료를 최대 1초 대기.
    func stop() {
        atomicState.setTapEnabled(false)
        let loop: CFRunLoop? = withLifecycleLock {
            stopping = true
            return runLoop
        }
        if let loop {
            CFRunLoopPerformBlock(loop, CFRunLoopMode.commonModes.rawValue) { [weak self] in
                guard let self else { return }
                if let tap = self.withLifecycleLock({ self.tap }) {
                    CGEvent.tapEnable(tap: tap, enable: false)
                    CFMachPortInvalidate(tap)
                }
                CFRunLoopStop(loop)
            }
            CFRunLoopWakeUp(loop)
            _ = finished.wait(timeout: .now() + 1)
        }
        withLifecycleLock {
            thread = nil
            runLoop = nil
            tap = nil
        }
    }

    private func run() {
        autoreleasepool {
            var mask =
                (CGEventMask(1) << CGEventType.leftMouseDown.rawValue)
                | (CGEventMask(1) << CGEventType.keyDown.rawValue)
            // 이름이 없는 손짓 이벤트도 원시 값에 해당하는 마스크 비트로 구독.
            for raw in FullscreenIntentEventBridge.gestureEventRawValues {
                mask |= (CGEventMask(1) << CGEventMask(raw))
            }
            guard
                let tap = CGEvent.tapCreate(
                    tap: .cgSessionEventTap,
                    place: .headInsertEventTap,
                    options: .defaultTap,
                    eventsOfInterest: mask,
                    callback: Self.callback,
                    userInfo: Unmanaged.passUnretained(self).toOpaque()
                )
            else {
                logger.error("event-tap-create-failed")
                finished.signal()
                return
            }
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            let currentLoop = CFRunLoopGetCurrent()
            let shouldStop = withLifecycleLock {
                self.tap = tap
                runLoop = currentLoop
                return stopping
            }
            guard !shouldStop else {
                CFMachPortInvalidate(tap)
                finished.signal()
                return
            }
            CFRunLoopAddSource(currentLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            atomicState.setTapEnabled(true)
            CFRunLoopRun()
            atomicState.setTapEnabled(false)
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            finished.signal()
        }
    }

    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let owner = Unmanaged<FullscreenIntentEventTapThread>.fromOpaque(userInfo).takeUnretainedValue()
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            owner.handleDisabled(type: type)
        } else {
            owner.bridge.handle(type: type, event: event)
        }
        return Unmanaged.passUnretained(event)
    }

    /// 제한 횟수 안에서만 시스템이 중단한 이벤트 탭을 복구.
    private func handleDisabled(type: CGEventType) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldReenable: Bool = withRecoveryLock {
            recoveryPolicy.recordDisable(type, at: now)
        }
        guard shouldReenable, let tap = withLifecycleLock({ stopping ? nil : self.tap }) else {
            atomicState.setTapEnabled(false)
            logger.fault("event-tap-fused type=\(type.rawValue, privacy: .public)")
            return
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        atomicState.setTapEnabled(true)
        logger.error("event-tap-reenabled type=\(type.rawValue, privacy: .public)")
    }

    private func withLifecycleLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&lifecycleLock)
        defer { os_unfair_lock_unlock(&lifecycleLock) }
        return body()
    }

    private func withRecoveryLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&recoveryLock)
        defer { os_unfair_lock_unlock(&recoveryLock) }
        return body()
    }
}

/// 입력 의도와 최신 AX 상태를 연결하여 실제 전체 화면 전환 전 숨김 요청 발행.
@MainActor
final class FullscreenIntentMonitor {
    enum ContextChange {
        case activeApplication(pid_t?)
        case focusedWindow
        case windowDestroyed(CGWindowID?)
    }

    /// 백그라운드 AX 조회 결과를 읽기 전용으로 메인 스레드에 전달. 값과 참조를 전달 후 변경하지 않음.
    private struct AXReadResult: @unchecked Sendable {
        let element: AXUIElement
        let pid: pid_t
        let windowID: CGWindowID
        let buttonFrame: CGRect
        let windowFrame: CGRect
        let screenCGFrame: CGRect
        let isFullscreen: Bool
        let buttonEnabled: Bool
    }

    /// AX 참조를 작업 종료까지 유지하고 알림 등록·해제는 전용 직렬 큐에서만 수행.
    /// 콜백 포인터는 큐에서 역참조하지 않으며 실행 루프 연결·해제는 메인 액터에서 관리.
    private struct AXNotificationTarget: @unchecked Sendable {
        let observer: AXObserver
        let element: AXUIElement
        let refcon: UnsafeMutableRawPointer?
    }

    private let logger = Logger(
        subsystem: TaskbarIdentity.bundleID,
        category: "FullscreenIntent"
    )
    private let atomicState = FullscreenIntentAtomicState()
    private let onIntent: (FullscreenIntentRequest) -> Void
    /// 전환 방향과 미리 숨길 작업표시줄 화면의 UUID 전달.
    private let onSpaceSwitchIntent: (SpaceSwitchDirection, _ displayUUID: String) -> Void
    private let onContextChange: (ContextChange) -> Void
    private let spaceSwitchEnabled: Bool
    private lazy var bridge = FullscreenIntentEventBridge(
        state: atomicState,
        logger: logger,
        spaceSwitchEnabled: spaceSwitchEnabled,
        onIntent: { [weak self] request in self?.accept(request) },
        onSpaceSwitchIntent: { [weak self] direction, displayUUID in
            guard let self, self.started else { return }
            self.onSpaceSwitchIntent(direction, displayUUID)
        },
        onGestureSample: { [weak self] event in
            // 터치 정보를 읽을 수 있도록 메인 스레드에서 NSEvent 생성.
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.processGestureSample(event) }
            }
        }
    )
    private lazy var tapThread = FullscreenIntentEventTapThread(
        logger: logger,
        bridge: bridge,
        atomicState: atomicState
    )

    private var workspaceActivationObserver: NSObjectProtocol?
    private var axObserver: AXObserver?
    /// AX 알림 등록·해제는 대상 앱 응답을 기다리므로 직렬 백그라운드 큐에서 실행.
    /// 알림 순서를 유지하고 관찰자·실행 루프·상태 관리는 메인 스레드에 유지.
    nonisolated private static let axRegistrationQueue = DispatchQueue(
        label: "\(TaskbarIdentity.bundleID).fullscreen-intent-ax-registration"
    )
    private var appElement: AXUIElement?
    private var focusedElement: AXUIElement?
    private var focusedWindowID: CGWindowID?
    private var activePID: pid_t?
    /// 작업표시줄이 있는 화면의 CG 좌표. macOS 15 이전의 CGRect Hashable 제한 때문에 배열 사용.
    private var panelScreenCGFrames: [CGRect] = []
    private var observationGeneration: UInt64 = 0
    private var cacheGeneration: UInt64 = 0
    private var refreshCoalescer = FullscreenIntentRefreshCoalescer()
    /// 손짓 상태는 메인 스레드에서만 갱신.
    private var swipeTracker = SpaceSwipeTracker()
    private var spaceObserver: NSObjectProtocol?
    private var screenObserver: NSObjectProtocol?
    private var started = false

    init(
        spaceSwitchEnabled: Bool = DebugSwitch.spaceIntent.isEnabled(in: ProcessInfo.processInfo.environment),
        onIntent: @escaping (FullscreenIntentRequest) -> Void,
        onSpaceSwitchIntent: @escaping (SpaceSwitchDirection, _ displayUUID: String) -> Void,
        onContextChange: @escaping (ContextChange) -> Void
    ) {
        self.spaceSwitchEnabled = spaceSwitchEnabled
        self.onIntent = onIntent
        self.onSpaceSwitchIntent = onSpaceSwitchIntent
        self.onContextChange = onContextChange
    }

    /// Space·화면 변경 시 모든 화면의 배치를 UUID 기준으로 갱신.
    /// 이벤트 탭에서는 SkyLight를 호출하지 않고 이 캐시만 읽음.
    func refreshSpaceLayout() {
        guard started, spaceSwitchEnabled else { return }
        let natural =
            UserDefaults.standard.object(forKey: "com.apple.swipescrolldirection")
            .map { ($0 as? Bool) ?? true } ?? true
        let entries: [SpaceLayoutDirectory.Entry] = NSScreen.screens.compactMap { screen in
            guard let uuid = ManagedSpaceLayoutReader.displayUUIDString(for: screen),
                let layout = ManagedSpaceLayoutReader.layout(forDisplayUUID: uuid)
            else { return nil }
            return SpaceLayoutDirectory.Entry(displayUUID: uuid, appKitFrame: screen.frame, layout: layout)
        }
        atomicState.replaceSpaceLayout(
            entries.isEmpty ? nil : SpaceLayoutDirectory(entries: entries),
            naturalScrolling: natural
        )
    }

    /// 활성 앱·Space·화면 알림과 입력 감시를 한 번 연결하고 초기 AX 상태 조회.
    func start() {
        guard !started else { return }
        started = true
        let center = NSWorkspace.shared.notificationCenter
        workspaceActivationObserver = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier
            Task { @MainActor [weak self] in self?.activate(pid: pid) }
        }
        spaceObserver = center.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                // 직전 손짓의 감속 이벤트를 새 Space 전환으로 오인하지 않도록 상태 초기화.
                self.swipeTracker.reset()
                self.refreshSpaceLayout()
                // Space 순서 반영이 약 420ms 늦을 수 있어 0.6초 뒤 재조회. 빠른 후속 손짓의 오래된 캐시 사용 방지.
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 600_000_000)
                    self?.refreshSpaceLayout()
                }
            }
        }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshSpaceLayout() }
        }
        tapThread.start()
        let initialPID = NSWorkspace.shared.runningApplications.first(where: { $0.isActive })?.processIdentifier
        activate(pid: initialPID)
        refreshSpaceLayout()
    }

    /// 세대와 캐시를 무효화한 뒤 알림·AX 관찰·이벤트 탭을 해제.
    func stop() {
        guard started else { return }
        started = false
        observationGeneration &+= 1
        cacheGeneration &+= 1
        refreshCoalescer.reset()
        atomicState.replaceSnapshot(nil)
        atomicState.replaceSpaceLayout(nil, naturalScrolling: true)
        let center = NSWorkspace.shared.notificationCenter
        if let observer = workspaceActivationObserver {
            center.removeObserver(observer)
            workspaceActivationObserver = nil
        }
        if let observer = spaceObserver {
            center.removeObserver(observer)
            spaceObserver = nil
        }
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        stopAXObservation()
        tapThread.stop()
    }

    /// 패널 생성·제거·화면 이동 후 전체 화면 목록 반영. 같은 목록이면 갱신 생략.
    func updatePanelScreens(_ frames: [CGRect]) {
        guard frames != panelScreenCGFrames else { return }
        panelScreenCGFrames = frames
        atomicState.updatePanelScreens(frames)
    }

    private static let mainTraceEnabled =
        DebugSwitch.spaceIntentTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    private var mainTraceSeen: UInt64 = 0
    private var mainTraceCounts: [String: Int] = [:]

    private func mainTrace(_ outcome: String) {
        guard Self.mainTraceEnabled else { return }
        mainTraceSeen &+= 1
        mainTraceCounts[outcome, default: 0] += 1
        guard mainTraceSeen % 60 == 0 else { return }
        let summary = mainTraceCounts.sorted { $0.key < $1.key }
            .map { "\($0.key)=\($0.value)" }.joined(separator: " ")
        logger.notice("[space-main] seen=\(self.mainTraceSeen, privacy: .public) \(summary, privacy: .public)")
    }

    /// 메인 스레드에서 터치 표본을 읽고 손짓 방향과 인접 전체 화면 Space 확인.
    private func processGestureSample(_ event: CGEvent) {
        defer { bridge.finishGestureHop() }
        guard started, spaceSwitchEnabled else { return mainTrace("not-started") }
        guard let context = atomicState.currentSpaceContext() else {
            return mainTrace("no-context")
        }
        guard let ns = NSEvent(cgEvent: event) else { return mainTrace("nsevent-nil") }
        // touching은 began·moved·stationary의 합집합. 단일 터치에 모두 요구하지 않고 교집합으로 판정.
        let all = ns.allTouches()
        let touching = all.filter { !$0.phase.intersection(.touching).isEmpty }
        mainTrace("all=\(all.count) touching=\(touching.count)")
        // 터치 정보가 없는 중간 손짓 이벤트는 건너뜀. 손을 뗀 것으로 초기화하지 않고 표본 시간 간격으로 종료 판정.
        guard !touching.isEmpty else { return }
        let xs = touching.map { $0.normalizedPosition.x }
        let ys = touching.map { $0.normalizedPosition.y }
        guard
            let direction = swipeTracker.consume(
                touches: touching.count,
                x: xs.reduce(0, +) / Double(xs.count),
                y: ys.reduce(0, +) / Double(ys.count),
                at: ProcessInfo.processInfo.systemUptime,
                naturalScrolling: context.naturalScrolling
            )
        else { return }
        // 세 손가락 손짓은 포인터가 있는 화면의 Space 배치로 판정.
        let mouse = NSEvent.mouseLocation
        guard let entry = context.layouts.entry(containing: mouse) else {
            return mainTrace("no-display-under-mouse")
        }
        var open = entry.layout.neighborIsFullscreen(direction)
        if !open {
            // 전환 직후 Space 순서가 늦게 반영될 수 있어 손짓마다 한 번만 즉시 재조회.
            // 그래도 인접 전체 화면이 없으면 종료하며, 지연 재시도로 늦은 숨김을 발행하지 않음.
            refreshSpaceLayout()
            open =
                atomicState.currentSpaceContext()?.layouts
                .entry(forDisplayUUID: entry.displayUUID)?.layout
                .neighborIsFullscreen(direction) ?? false
        }
        guard open else {
            mainTrace("gate-closed-\(direction.rawValue)")
            return
        }
        logger.notice("space-swipe direction=\(direction.rawValue, privacy: .public)")
        onSpaceSwitchIntent(direction, entry.displayUUID)
    }

    /// 읽어 둔 창·PID·세대가 여전히 현재 상태일 때만 패널에 요청 전달.
    private func accept(_ request: FullscreenIntentRequest) {
        guard
            FullscreenIntentCacheDecision.isCurrentRequest(
                request,
                snapshot: atomicState.currentSnapshot(),
                activePID: activePID,
                started: started
            )
        else {
            return
        }
        onIntent(request)
    }

    /// 활성 앱 변경 시 이전 AX 관찰과 캐시를 폐기하고 새 앱의 포커스 관찰 시작.
    private func activate(pid: pid_t?) {
        // 정지 전에 예약된 활성 앱 알림으로 AX 관찰을 다시 시작하지 않도록 차단.
        guard started else { return }
        guard activePID != pid || axObserver == nil else { return }
        activePID = pid
        observationGeneration &+= 1
        cacheGeneration &+= 1
        atomicState.replaceSnapshot(nil)
        stopAXObservation()
        onContextChange(.activeApplication(pid))
        guard let pid else { return }

        var observer: AXObserver?
        guard AXObserverCreate(pid, Self.axCallback, &observer) == .success,
            let observer
        else {
            return
        }
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.1)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        // 콜백용 메인 실행 루프를 먼저 연결하고 응답 대기가 필요한 AX 등록은 백그라운드에서 수행.
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        let target = AXNotificationTarget(observer: observer, element: app, refcon: refcon)
        Self.axRegistrationQueue.async {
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
        axObserver = observer
        appElement = app
        refreshCache()
    }

    private func stopAXObservation() {
        // 관찰자 해제로 등록 알림도 제거되므로 실행 루프 연결만 해제.
        // 앱 전환 중 이전 앱을 기다리는 동기 AX 알림 해제 호출 생략.
        if let observer = axObserver {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        axObserver = nil
        appElement = nil
        focusedElement = nil
        focusedWindowID = nil
    }

    /// 활성 앱의 AX 조회 요청을 병합하여 동시에 하나의 조회만 수행.
    private func refreshCache() {
        guard let pid = activePID else { return }
        guard let token = refreshCoalescer.request() else { return }
        startCacheRefresh(token: token, pid: pid)
    }

    /// 화면 좌표와 세대를 먼저 고정한 뒤 응답 대기가 필요한 AX 조회를 백그라운드에서 수행.
    private func startCacheRefresh(token: UInt64, pid: pid_t) {
        let expectedCache = cacheGeneration
        let expectedObservation = observationGeneration
        let screens = Self.screenFrames()
        Task.detached(priority: .userInitiated) {
            let result = Self.readAXState(pid: pid, screenFrames: screens)
            await MainActor.run { [weak self] in
                self?.finishCacheRefresh(
                    token: token,
                    result: result,
                    pid: pid,
                    expectedCache: expectedCache,
                    expectedObservation: expectedObservation
                )
            }
        }
    }

    /// 현재 세대의 결과만 게시하고 진행 중 들어온 요청은 한 번 더 조회.
    private func finishCacheRefresh(
        token: UInt64,
        result: AXReadResult?,
        pid: pid_t,
        expectedCache: UInt64,
        expectedObservation: UInt64
    ) {
        let completion = refreshCoalescer.complete(token: token)
        guard completion != .ignored else { return }

        if FullscreenIntentCacheDecision.shouldApplyRefresh(
            started: started,
            expectedObservation: expectedObservation,
            currentObservation: observationGeneration,
            expectedCache: expectedCache,
            currentCache: cacheGeneration,
            requestedPID: pid,
            activePID: activePID
        ) {
            if let result {
                registerFocusedElement(result.element, windowID: result.windowID)
                atomicState.replaceSnapshot(
                    FullscreenIntentSnapshot(
                        generation: expectedCache,
                        pid: result.pid,
                        focusedWindowID: result.windowID,
                        buttonFrame: result.buttonFrame,
                        windowFrame: result.windowFrame,
                        screenCGFrame: result.screenCGFrame,
                        panelScreenCGFrames: panelScreenCGFrames,
                        isFullscreen: result.isFullscreen,
                        buttonEnabled: result.buttonEnabled
                    )
                )
            } else {
                atomicState.replaceSnapshot(nil)
                unregisterFocusedElement(observer: axObserver)
            }
        }

        if case let .start(nextToken) = completion {
            guard started, let nextPID = activePID else {
                refreshCoalescer.reset()
                return
            }
            startCacheRefresh(token: nextToken, pid: nextPID)
        }
    }

    private func invalidateCache() {
        cacheGeneration &+= 1
        atomicState.replaceSnapshot(nil)
    }

    /// 포커스 창이 바뀔 때만 이동·크기·파괴 알림의 대상을 교체.
    private func registerFocusedElement(_ element: AXUIElement, windowID: CGWindowID) {
        guard let observer = axObserver else { return }
        if focusedWindowID == windowID { return }
        unregisterFocusedElement(observer: observer)
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let target = AXNotificationTarget(observer: observer, element: element, refcon: refcon)
        Self.axRegistrationQueue.async {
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
        focusedWindowID = windowID
    }

    /// 로컬 참조는 즉시 비우고 원격 알림 해제는 등록과 같은 직렬 큐에 예약.
    private func unregisterFocusedElement(observer: AXObserver?) {
        guard let observer, let element = focusedElement else {
            focusedElement = nil
            focusedWindowID = nil
            return
        }
        let target = AXNotificationTarget(observer: observer, element: element, refcon: nil)
        Self.axRegistrationQueue.async {
            AXObserverRemoveNotification(target.observer, target.element, kAXWindowMovedNotification as CFString)
            AXObserverRemoveNotification(target.observer, target.element, kAXWindowResizedNotification as CFString)
            AXObserverRemoveNotification(target.observer, target.element, kAXUIElementDestroyedNotification as CFString)
        }
        focusedElement = nil
        focusedWindowID = nil
    }

    /// 창 알림에서 캐시를 먼저 무효화하여 다음 입력이 이전 상태를 사용하지 않도록 처리.
    private func handleAXNotification(_ notification: CFString) {
        let name = notification as String
        if name == (kAXFocusedWindowChangedNotification as String) {
            invalidateCache()
            onContextChange(.focusedWindow)
            refreshCache()
        } else if name == (kAXWindowCreatedNotification as String) {
            // 전체 화면 전환의 임시 AX 요소 생성은 기존 창에서 포커스가 벗어났다는 근거가 아님.
            invalidateCache()
            refreshCache()
        } else if name == (kAXWindowMovedNotification as String)
            || name == (kAXWindowResizedNotification as String)
        {
            invalidateCache()
            refreshCache()
        } else if name == (kAXUIElementDestroyedNotification as String) {
            let windowID = focusedWindowID
            invalidateCache()
            onContextChange(.windowDestroyed(windowID))
            unregisterFocusedElement(observer: axObserver)
            refreshCache()
        }
    }

    private static let axCallback: AXObserverCallback = { _, _, notification, refcon in
        guard let refcon else { return }
        let monitor = Unmanaged<FullscreenIntentMonitor>.fromOpaque(refcon).takeUnretainedValue()
        // 메인 실행 루프의 알림 처리 중 캐시 무효화. 추가 큐 전달로 오래된 상태가 남는 시간 방지.
        MainActor.assumeIsolated {
            monitor.handleAXNotification(notification)
        }
    }

    /// 포커스 창과 전체 화면 버튼을 각 0.1초 제한으로 조회. 교차 면적이 가장 큰 화면에 귀속.
    nonisolated private static func readAXState(
        pid: pid_t,
        screenFrames: [CGRect]
    ) -> AXReadResult? {
        let reader = AXWindowReader()
        let app = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(app, 0.1)
        guard
            let focused = reader.elementAttribute(
                kAXFocusedWindowAttribute as CFString,
                from: app,
                maxAttempts: 1
            )
        else { return nil }
        _ = AXUIElementSetMessagingTimeout(focused, 0.1)
        guard reader.stringAttribute(kAXRoleAttribute as CFString, from: focused, maxAttempts: 1) == kAXWindowRole,
            let windowID = reader.cgWindowID(for: focused, maxAttempts: 1),
            let windowFrame = reader.frame(of: focused, maxAttempts: 1),
            let screenFrame = screenFrames.max(by: {
                $0.intersection(windowFrame).area < $1.intersection(windowFrame).area
            }),
            screenFrame.intersects(windowFrame),
            let button = reader.elementAttribute(
                "AXFullScreenButton" as CFString,
                from: focused,
                maxAttempts: 1
            )
        else { return nil }
        _ = AXUIElementSetMessagingTimeout(button, 0.1)
        guard let buttonFrame = reader.frame(of: button, maxAttempts: 1) else { return nil }
        let isAXFullscreen =
            reader.boolAttribute(
                "AXFullScreen" as CFString,
                from: focused,
                maxAttempts: 1
            ) ?? false
        let isFullscreen = FullscreenWindowClassifier.isFullscreen(
            role: kAXWindowRole,
            isAXFullscreen: isAXFullscreen,
            windowFrame: windowFrame,
            // 전체 화면 버튼이 확인된 창이므로 데스크톱 오버레이 계층을 별도로 조회하지 않음.
            windowLayer: nil,
            screenCGFrame: screenFrame
        )
        return AXReadResult(
            element: focused,
            pid: pid,
            windowID: windowID,
            buttonFrame: buttonFrame,
            windowFrame: windowFrame,
            screenCGFrame: screenFrame,
            isFullscreen: isFullscreen,
            buttonEnabled: reader.boolAttribute(
                kAXEnabledAttribute as CFString,
                from: button,
                maxAttempts: 1
            ) ?? false
        )
    }

    /// 같은 화면 목록의 주 화면 높이를 기준으로 AppKit 좌표를 Quartz 좌표로 변환.
    private static func screenFrames() -> [CGRect] {
        let screens = NSScreen.screens
        let primaryHeight = screens.first?.frame.maxY ?? 0
        return screens.map { screen in
            let frame = screen.frame
            return CGRect(
                x: frame.minX,
                y: primaryHeight - frame.maxY,
                width: frame.width,
                height: frame.height
            )
        }
    }
}

extension CGRect {
    fileprivate var area: CGFloat { isNull ? 0 : width * height }
}
