import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

private let windowLiftAXMessagingTimeout: TimeInterval = 0.1

/// 작업표시줄이 상시 표시된 화면마다 창 조정에 사용할 영역 제공.
@MainActor
protocol WindowLiftAvoidanceHost: AnyObject {
    func windowLiftAvoidanceContexts() -> [WindowLiftAvoidanceContext]
}

@MainActor
final class WindowLiftAvoidanceController {
    /// 세션 종료 후에도 쓰기 작업과 복원 큐가 공유하는 적용 프레임과 확인 대기 요청.
    @MainActor private final class GeneralWindowWrite {
        var appliedFrame: CGRect?
        var unverifiedFrame: CGRect?
    }

    private struct ManagedFrames {
        let kind: WindowLiftAvoidance.Kind
        var generalWrite: GeneralWindowWrite?
        let nativeAppKit: CGRect
        let targetAppKit: CGRect
        let nativeQuartz: CGRect
        let targetQuartz: CGRect
        let primaryScreenHeight: CGFloat
    }

    @MainActor private final class PendingRestoration {
        let frames: ManagedFrames
        /// 복원 등록 뒤 PID가 재사용됐는지 확인하는 데 쓰는 프로세스 시작 시각.
        let processStart: timeval?
        let userFrame: CGRect?
        var progress: WindowLiftAvoidance.FrameRestoreProgress?

        init(frames: ManagedFrames, processStart: timeval?, userFrame: CGRect? = nil) {
            self.frames = frames
            self.processStart = processStart
            self.userFrame = userFrame
        }
    }

    private enum ValidationStage: String {
        case candidateMoved
        case handleUnavailable
        case roleUnavailable
        case unsupportedRole
        case fullscreen
        case minimized
        case frameUnavailable
        case frameMismatch
        case capabilityUnavailable
        case sizeNotSettable
    }

    private enum ValidationOutcome {
        case ready(AXWindowHandle)
        case transient(ValidationStage)
        case unsupported(ValidationStage)
    }

    /// 세션을 정리한 뒤 같은 창을 다시 조정할 수 있는 조건.
    private enum SuppressionRequest {
        case none
        /// 원래 프레임이 돌아올 때까지 재조정 보류. 사용자 조작으로 판단한 경우 새 분할·일반 창 배치도 허용.
        case untilNative(userEra: Bool)
        /// 앱이 창 크기를 되돌린 경우 재시도 횟수를 보존. 잠시 다른 프레임을 거쳐 돌아와도 같은 회차로 처리.
        case afterAppAnswer
    }

    private struct DetourCarry {
        let standoffRounds: Int
        let clearedAt: TimeInterval
    }

    private enum OperationOutcome {
        case transientValidation(ValidationStage)
        case unsupportedValidation(ValidationStage)
        case write(WindowLiftFrameWriter.Outcome)
    }

    private static let trackedProbeInterval = WindowLiftAvoidance.trackedSessionProbeInterval
    /// 인스턴스 없이 실행하는 복원 작업의 로그.
    nonisolated private static let restoreLogger = Logger(
        subsystem: TaskbarIdentity.bundleID,
        category: "WindowLiftAvoidance"
    )

    private weak var host: WindowLiftAvoidanceHost?
    private let logger = Logger(
        subsystem: TaskbarIdentity.bundleID,
        category: "WindowLiftAvoidance"
    )
    private var pollTimer: Timer?
    private var pollTimerInterval: TimeInterval?
    private var eventPollTimer: Timer?
    private var eventPollCoalescer = WindowLiftAvoidance.EventPollCoalescer()
    private var scanTask: Task<Void, Never>?
    private var trackedProbeTimer: Timer?
    private var trackedProbeTask: Task<Void, Never>?
    private var restoreTask: Task<Void, Never>?
    private var writeTasks: [WindowLiftAvoidance.WindowKey: Task<Void, Never>] = [:]
    private var writeDrainTasks: [WindowLiftAvoidance.WindowKey: [Task<Void, Never>]] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var geometryObserver: FrontmostWindowGeometryObserver?
    private var states: [WindowLiftAvoidance.WindowKey: WindowLiftAvoidance.SessionState] = [:]
    private var managedFrames: [WindowLiftAvoidance.WindowKey: ManagedFrames] = [:]
    private var suppressedFrames: [WindowLiftAvoidance.WindowKey: ManagedFrames] = [:]
    /// 사용자 조작으로 세션이 끝나 재조정을 보류한 창. 항상 suppressedFrames의 일부이며 두 기록을 함께 갱신.
    private var userEraSuppressedKeys: Set<WindowLiftAvoidance.WindowKey> = []
    /// 앱이 창을 되돌려 재조정을 보류한 창의 회차. 사용자 조작으로 분류한 창은 제외.
    private var detourCarries: [WindowLiftAvoidance.WindowKey: DetourCarry] = [:]
    private var observationWatermarks: [WindowLiftAvoidance.WindowKey: UInt64] = [:]
    private var validationGenerations: [WindowLiftAvoidance.WindowKey: UInt64] = [:]
    private var lastTraceClassifications: [WindowLiftAvoidance.WindowKey: WindowLiftAvoidance.FrameClassification] = [:]
    /// 마지막으로 관찰한 화면별 작업표시줄 영역. 영역 구성이 바뀌면 모든 관리 창을 복원하고 다시 탐색.
    private var lastContexts: [WindowLiftAvoidanceContext] = []
    /// 창마다 세션이 시작된 화면을 기억해 후속 관찰에도 같은 좌표계와 작업표시줄 영역을 적용.
    private var sessionContexts: [WindowLiftAvoidance.WindowKey: WindowLiftAvoidanceContext] = [:]
    /// 세션 밖에서 안정된 마지막 사용자 프레임. 제목 표시줄을 다시 이중 클릭하면 이 크기로 복원.
    private var userFrames: [WindowLiftAvoidance.WindowKey: WindowLiftAvoidance.UserFrameMemory] = [:]
    private var clickSampler = WindowLiftAvoidance.ClickCounterSampler()
    private var lastDoubleClick: WindowLiftAvoidance.DoubleClick?
    private var nextGeneration: UInt64 = 0
    private var scanGeneration: UInt64 = 0
    private var trackedProbeGeneration: UInt64 = 0
    private var restoreGeneration: UInt64 = 0
    private var scanInFlight = false
    private var usesAnimatedLift = false
    /// 최대화 창 조정에 하단 분할 창을 포함할지 결정하는 DOCK_WINDOW_LIFT_TILES 값.
    private var includesTiles = false
    private var traceEnabled = false
    private var periodicPollCount: UInt64 = 0
    private var eventPollCount: UInt64 = 0
    private var trailingEventPollCount: UInt64 = 0
    private var isEnabled = false
    /// 최대화·분할 창 설정은 기본적으로 꺼짐. 권한 복구로 재시작할 때도 AppDelegate가 동기화한 사용자 설정을 따름.
    private var isEnabledBySetting = false
    private var generalWindowsEnabled = false
    private var mouseMonitor: Any?
    private var generalDrag: (key: WindowLiftAvoidance.WindowKey, initialFrame: CGRect, dragCount: UInt32)?

    private var modes: WindowLiftAvoidance.Modes {
        .init(maximized: isEnabledBySetting, tiles: isEnabledBySetting && includesTiles, general: generalWindowsEnabled)
    }

    /// 접근성 권한이 불확실한 동안 쓰기를 멈추고 세션·재조정 보류·복원 큐를 보존.
    private var isPermissionFrozen = false
    private var freezeGeneration: UInt64 = 0
    /// 복원이 끝났거나 창 소유권이 바뀐 항목만 제거. 권한 상실로 미뤄진 항목은 큐에 유지.
    private var pendingRestorations: [WindowLiftAvoidance.WindowKey: PendingRestoration] = [:]
    /// 취소 후에도 AX 호출의 응답을 기다리는 작업. 이전 작업의 롤백이 복원을 덮지 않도록 완료까지 대기.
    private var pendingDrains: [Task<Void, Never>] = []
    private let isTrustedProbe: () -> Bool
    private let onPermissionUncertain: () -> Void

    init(
        host: WindowLiftAvoidanceHost,
        isTrustedProbe: @escaping () -> Bool = { AXIsProcessTrusted() },
        onPermissionUncertain: @escaping () -> Void
    ) {
        self.host = host
        self.isTrustedProbe = isTrustedProbe
        self.onPermissionUncertain = onPermissionUncertain
    }

    // MARK: - 손쉬운 사용 권한 확인

    /// 첫 권한 조회 실패 때 창 스냅샷을 보존하고 감시 중단.
    func beginPermissionUncertainty() {
        enterFreeze(reason: "permissionUncertain")
    }

    /// 이전 쓰기의 완료를 기다린 뒤 최신 권한 확인 결과에 따라 세션을 정리하고 감시 재개.
    func endPermissionUncertainty() {
        guard isPermissionFrozen else { return }
        freezeGeneration &+= 1
        let generation = freezeGeneration
        let drains = pendingDrains

        Task { @MainActor [weak self] in
            for task in drains { await task.value }
            guard let self, self.freezeGeneration == generation, self.isPermissionFrozen else { return }
            self.pendingDrains.removeAll()
            self.isPermissionFrozen = false
            self.convergeFrozenSessions()
            if self.isEnabledBySetting || self.generalWindowsEnabled {
                self.start()
            } else {
                self.stop()
            }
        }
    }

    /// 권한 복구와 종료가 겹쳐도 이전 쓰기와 복원 작업의 완료까지 대기.
    func restoreAndStopForPermissionRecovery() async {
        freezeGeneration &+= 1
        // 재진입한 호출과 대기 목록을 공유하고, 대기 중 추가된 작업도 다음 순회에서 처리.
        while !pendingDrains.isEmpty {
            let drains = pendingDrains
            for task in drains { await task.value }
            pendingDrains.removeAll { drains.contains($0) }
        }

        isPermissionFrozen = false
        stop()
        while let task = restoreTask {
            await task.value
        }
    }

    /// 감시와 쓰기를 중단하고 진행 중인 AX 작업은 해제 전에 기다릴 목록으로 이동.
    private func enterFreeze(reason: String) {
        // 해제를 기다리는 중에 새 미승인 결과가 들어오면 이전 해제 요청을 무효화.
        freezeGeneration &+= 1
        guard !isPermissionFrozen else { return }
        isPermissionFrozen = true
        // 이미 메인 큐에 들어간 탐색 요청도 실행되지 않도록 비활성화.
        isEnabled = false
        pollTimer?.invalidate()
        pollTimer = nil
        pollTimerInterval = nil
        resetEventPolling()
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        scanInFlight = false
        stopTrackedProbe()
        if let restoreTask {
            restoreGeneration &+= 1
            restoreTask.cancel()
            pendingDrains.append(restoreTask)
            self.restoreTask = nil
        }
        updateGeneralMouseMonitor()
        geometryObserver?.stop()
        geometryObserver = nil
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        for task in writeTasks.values {
            task.cancel()
            pendingDrains.append(task)
        }
        for tasks in writeDrainTasks.values { pendingDrains.append(contentsOf: tasks) }
        writeTasks.removeAll()
        writeDrainTasks.removeAll()

        logger.notice(
            """
            lift frozen reason=\(reason, privacy: .public) \
            sessions=\(self.states.count, privacy: .public) \
            pending=\(self.pendingRestorations.count, privacy: .public)
            """
        )
    }

    /// 권한 중단 중 끝난 일반 창 쓰기는 확인 여부에 따라 완료 또는 후속 관찰 대기. 나머지 쓰기는 재조정 보류.
    private func convergeFrozenSessions() {
        let stalled = states.compactMap { key, state -> WindowLiftAvoidance.WindowKey? in
            if case .writing = state { return key }
            return nil
        }
        for key in stalled {
            if managedFrames[key]?.generalWrite?.unverifiedFrame != nil { continue }
            if let frame = managedFrames[key]?.generalWrite?.appliedFrame, case let .writing(attempt) = states[key] {
                finishOperation(
                    for: key,
                    generation: attempt.generation,
                    outcome: .write(.completed(frame, reliftCount: attempt.reliftCount, anomalies: []))
                )
                continue
            }
            clearManagedSession(
                for: key,
                cancelWriter: false,
                reason: "permissionUnfreeze",
                suppression: .untilNative(userEra: false)
            )
        }
    }

    /// 권한이 불확실하면 복원에 필요한 세션 기록 유지.
    private func canMutateSessions() -> Bool { !isPermissionFrozen }

    /// 별도 권한 안내 없이 신뢰 상태 재확인. 5초 주기의 권한 감시보다 먼저 화면이 바뀌어도 복원 기록 보호.
    /// 관리 중인 창이 있으면 0.2초, 유휴 상태에서는 1초 간격으로 확인.
    private func ensureTrustedOrFreeze() -> Bool {
        if isPermissionFrozen { return false }
        guard isTrustedProbe() else {
            enterFreeze(reason: "selfCheck")
            onPermissionUncertain()
            return false
        }
        return true
    }

    deinit {
        MainActor.assumeIsolated { stop() }
    }

    /// 창 종류별 설정을 동기화하고 꺼진 종류만 복원. 권한 확인 중에는 새 설정을 기억했다가 확인 후 적용.
    func setEnabledBySetting(_ enabled: Bool, generalWindowsEnabled: Bool = false) {
        guard isEnabledBySetting != enabled || self.generalWindowsEnabled != generalWindowsEnabled else { return }
        isEnabledBySetting = enabled
        self.generalWindowsEnabled = generalWindowsEnabled
        guard !isPermissionFrozen else { return }
        guard enabled || generalWindowsEnabled else {
            stop()
            return
        }
        if isEnabled {
            restoreDisabledKinds()
            updateGeneralMouseMonitor()
            poll()
        } else {
            start()
        }
    }

    /// 현재 설정에 맞춰 화면 감시를 시작. 권한 복귀 뒤에는 비활성 종류의 창부터 복원.
    private func start(environment: [String: String] = ProcessInfo.processInfo.environment) {
        guard !isEnabled, !isPermissionFrozen else { return }
        guard isEnabledBySetting || generalWindowsEnabled else { return }
        guard DebugSwitch.windowLift.isEnabled(in: environment) else {
            logger.info("window lift disabled by DOCK_WINDOW_LIFT=0")
            return
        }

        isEnabled = true
        usesAnimatedLift = DebugSwitch.windowLiftAnim.isEnabled(in: environment)
        includesTiles = DebugSwitch.windowLiftTiles.isEnabled(in: environment)
        traceEnabled = DebugSwitch.windowLiftTrace.isEnabled(in: environment)
        periodicPollCount = 0
        eventPollCount = 0
        trailingEventPollCount = 0
        subscribeWorkspaceNotifications()
        restoreDisabledKinds()
        updateGeneralMouseMonitor()

        let geometryObserver = FrontmostWindowGeometryObserver()
        geometryObserver.onEvent = { [weak self] _ in
            self?.requestEventPoll()
        }
        self.geometryObserver = geometryObserver
        let initialPID = NSWorkspace.shared.runningApplications.first(where: { $0.isActive })?
            .processIdentifier
        geometryObserver.start(pid: initialPID)

        updatePollTimerLifecycle()
        poll()
        if traceEnabled {
            logger.info(
                "window lift trace started animated=\(self.usesAnimatedLift, privacy: .public) tiles=\(self.includesTiles, privacy: .public)"
            )
        }
    }

    func stop() {
        // 권한 확인 중에 감시가 이미 꺼졌어도 보존한 세션과 남은 복원 항목 처리.
        guard
            isEnabled || pollTimer != nil || geometryObserver != nil
                || !states.isEmpty || !pendingRestorations.isEmpty
        else { return }
        tracePollSummary(reason: "stop")
        isEnabled = false
        pollTimer?.invalidate()
        pollTimer = nil
        pollTimerInterval = nil
        resetEventPolling()
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        scanInFlight = false
        stopTrackedProbe()
        updateGeneralMouseMonitor()
        geometryObserver?.stop()
        geometryObserver = nil
        for observer in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()
        restoreSettledWindowsAndClearSessions()
        lastContexts = []
        sessionContexts.removeAll()
        userFrames.removeAll()
        lastDoubleClick = nil
    }

    /// 호출자가 권한을 재확인한 정상 종료에서는 동결을 풀고 이전 쓰기와 복원 완료까지 대기.
    func stopAndRestore() async {
        await restoreAndStopForPermissionRecovery()
    }

    /// 다른 앱의 창에서 발생한 드래그만 감시. 일반 창 기능이 꺼지거나 중단되면 모니터 해제.
    private func updateGeneralMouseMonitor() {
        guard isEnabled, generalWindowsEnabled else {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            mouseMonitor = nil
            generalDrag = nil
            return
        }
        guard mouseMonitor == nil else { return }
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.observeGeneralMouseEvent(event) }
        }
    }

    /// 같은 창에서 실제 드래그와 프레임 변경을 함께 확인한 경우에만 사용자 조작으로 처리.
    private func observeGeneralMouseEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown {
            generalDrag = nil
            guard !managedFrames.isEmpty || !suppressedFrames.isEmpty else { return }
            let number =
                event.windowNumber > 0
                ? event.windowNumber : NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            guard let windowID = CGWindowID(exactly: number) else { return }
            let tracked =
                managedFrames.first { $0.key.cgWindowID == windowID && $0.value.kind == .general }
                ?? suppressedFrames.first { $0.key.cgWindowID == windowID && $0.value.kind == .general }
            guard let key = tracked?.key, let frame = WindowLiftCGWindowProbe.frame(for: key) else { return }
            generalDrag = (
                key, frame, CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDragged)
            )
            return
        }
        defer { generalDrag = nil }
        guard let drag = generalDrag,
            CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDragged) != drag.dragCount,
            let frame = WindowLiftCGWindowProbe.frame(for: drag.key),
            WindowLiftAvoidance.generalWindowObservation(at: frame, target: drag.initialFrame, userDraggedWindow: true)
                == .relinquish
        else { return }
        clearManagedSession(for: drag.key, cancelWriter: true, reason: "userResizedGeneralWindow")
        poll()
    }

    /// 활성 앱이 바뀌면 이전 앱의 쓰기를 취소하고 새 앱의 창 이벤트를 구독.
    private func subscribeWorkspaceNotifications() {
        let center = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let activePID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.cancelWrites(except: activePID)
                    self.geometryObserver?.activate(pid: activePID)
                    self.requestEventPoll()
                }
            }
        )
        workspaceObservers.append(
            center.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let pid = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                    .processIdentifier
                Task { @MainActor [weak self] in
                    guard let self, let pid else { return }
                    self.removeStates(forPID: pid)
                }
            }
        )
    }

    private func hostContexts() -> [WindowLiftAvoidanceContext] {
        host?.windowLiftAvoidanceContexts() ?? []
    }

    /// 화면 구성을 먼저 맞춘 뒤 한 번에 한 스캔만 실행. 결과는 스캔을 시작한 세대로 구분.
    private func poll() {
        guard isEnabled, ensureTrustedOrFreeze() else { return }
        let contexts = hostContexts()
        reconcileContexts(contexts)
        guard !contexts.isEmpty, !scanInFlight, restoreTask == nil else { return }

        scanInFlight = true
        scanGeneration &+= 1
        let generation = scanGeneration
        nextGeneration &+= 1
        let observationGeneration = nextGeneration
        let tracked = !states.isEmpty || !suppressedFrames.isEmpty
        let selfPID = pid_t(ProcessInfo.processInfo.processIdentifier)
        let modes = modes
        let trackedKeys = Set(states.keys)
        scanTask = Task.detached { [weak self] in
            let result = WindowLiftCGWindowProbe.capture(
                on: contexts,
                excludingPID: selfPID,
                includeLiveWindowKeys: tracked,
                modes: modes,
                trackedKeys: trackedKeys
            )
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.handleScanResult(
                    result,
                    contexts: contexts,
                    scanGeneration: generation,
                    observationGeneration: observationGeneration
                )
            }
        }
    }

    /// 추적·보류·복원 중에는 빠르게 확인하고 유휴 상태에서는 타이머 간격을 늘림.
    private func updatePollTimerLifecycle() {
        guard isEnabled else {
            pollTimer?.invalidate()
            pollTimer = nil
            pollTimerInterval = nil
            return
        }

        let interval = WindowLiftAvoidance.PollCadence.interval(
            hasSessions: !states.isEmpty,
            hasSuppressedFrames: !suppressedFrames.isEmpty,
            isRestoring: restoreTask != nil
        )
        guard pollTimer == nil || pollTimerInterval != interval else { return }

        let previousInterval = pollTimerInterval
        if traceEnabled, let previous = previousInterval {
            logger.info(
                "lift trace cadence from=\(previous, privacy: .public) to=\(interval, privacy: .public)"
            )
        }
        pollTimer?.invalidate()
        resetEventPolling()
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.periodicPollCount &+= 1
                self.poll()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
        pollTimerInterval = interval

        // 0.2초 감시에서 유휴 주기로 바뀔 때 한 번 더 탐색해 일시적 검증 실패 뒤의 변화를 확인.
        if previousInterval == WindowLiftAvoidance.globalDetectionInterval,
            interval == WindowLiftAvoidance.PollCadence.idleInterval
        {
            Task { @MainActor [weak self] in self?.requestEventPoll() }
        }
    }

    private var usesFastPollCadence: Bool {
        pollTimerInterval == WindowLiftAvoidance.globalDetectionInterval
    }

    /// 유휴 감시 중에만 AX 알림을 병합해 전체 스캔 요청. 빠른 감시 중에는 기존 주기 사용.
    private func requestEventPoll() {
        guard isEnabled, !usesFastPollCadence else { return }
        let action = eventPollCoalescer.request(
            at: ProcessInfo.processInfo.systemUptime,
            scanInFlight: scanInFlight
        )
        performEventPollAction(action, trailing: false)
    }

    private func finishEventPollAfterScan() {
        guard isEnabled, !usesFastPollCadence else { return }
        let action = eventPollCoalescer.scanCompleted(
            at: ProcessInfo.processInfo.systemUptime
        )
        performEventPollAction(action, trailing: true)
    }

    private func performEventPollAction(
        _ action: WindowLiftAvoidance.EventPollCoalescer.Action,
        trailing: Bool
    ) {
        switch action {
        case .none:
            break
        case .start:
            eventPollTimer?.invalidate()
            eventPollTimer = nil
            if trailing {
                trailingEventPollCount &+= 1
            } else {
                eventPollCount &+= 1
            }
            poll()
        case .schedule(let delay):
            guard eventPollTimer == nil else { return }
            let timer = Timer(timeInterval: max(0, delay), repeats: false) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.eventPollTimer = nil
                    let action = self.eventPollCoalescer.cooldownFired(
                        at: ProcessInfo.processInfo.systemUptime,
                        scanInFlight: self.scanInFlight
                    )
                    self.performEventPollAction(action, trailing: true)
                }
            }
            RunLoop.main.add(timer, forMode: .common)
            eventPollTimer = timer
        }
    }

    private func resetEventPolling() {
        eventPollTimer?.invalidate()
        eventPollTimer = nil
        eventPollCoalescer.reset()
    }

    private func tracePollSummary(reason: String) {
        guard traceEnabled else { return }
        logger.info(
            "lift trace poll-summary reason=\(reason, privacy: .public) periodic=\(self.periodicPollCount, privacy: .public) event=\(self.eventPollCount, privacy: .public) trailing=\(self.trailingEventPollCount, privacy: .public)"
        )
    }

    /// 진행 중인 세션이 있고 복원이 없을 때만 개별 창을 짧은 주기로 감시.
    private func updateTrackedProbeLifecycle() {
        guard isEnabled, !states.isEmpty, restoreTask == nil else {
            stopTrackedProbe()
            return
        }
        guard trackedProbeTimer == nil else { return }

        let timer = Timer(timeInterval: Self.trackedProbeInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.probeTrackedFrames() }
        }
        RunLoop.main.add(timer, forMode: .common)
        trackedProbeTimer = timer
    }

    private func stopTrackedProbe() {
        trackedProbeTimer?.invalidate()
        trackedProbeTimer = nil
        clickSampler.reset()
        trackedProbeGeneration &+= 1
        trackedProbeTask?.cancel()
        trackedProbeTask = nil
    }

    private func probeTrackedFrames() {
        guard isEnabled,
            restoreTask == nil,
            trackedProbeTask == nil,
            !lastContexts.isEmpty
        else {
            updateTrackedProbeLifecycle()
            return
        }
        let contexts = lastContexts
        guard hostContexts() == contexts else {
            stopTrackedProbe()
            return
        }

        sessionContexts = sessionContexts.filter { states[$0.key] != nil }
        let keys = Set(states.keys)
        guard !keys.isEmpty else {
            updateTrackedProbeLifecycle()
            return
        }
        sampleClicks()

        trackedProbeGeneration &+= 1
        let generation = trackedProbeGeneration
        nextGeneration &+= 1
        let observationGeneration = nextGeneration
        trackedProbeTask = Task.detached { [weak self] in
            let frames = WindowLiftCGWindowProbe.frames(for: keys)
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                self?.handleTrackedProbeResult(
                    frames,
                    contexts: contexts,
                    probeGeneration: generation,
                    observationGeneration: observationGeneration
                )
            }
        }
    }

    /// 늦게 도착한 프레임이 바뀐 화면 구성이나 이미 끝난 감시에 반영되지 않게 검증.
    private func handleTrackedProbeResult(
        _ quartzFrames: [WindowLiftAvoidance.WindowKey: CGRect],
        contexts: [WindowLiftAvoidanceContext],
        probeGeneration: UInt64,
        observationGeneration: UInt64
    ) {
        guard probeGeneration == trackedProbeGeneration else { return }
        trackedProbeTask = nil
        guard hostContexts() == contexts else {
            stopTrackedProbe()
            return
        }
        guard restoreTask == nil else { return }

        for (key, quartzFrame) in quartzFrames {
            // 작업표시줄이 숨거나 화면 연결이 끊어진 경우 화면 재조정 단계에서 창을 복원.
            guard let context = sessionContexts[key], contexts.contains(context) else { continue }
            _ = handleTrackedObservation(
                quartzFrame,
                for: key,
                context: context,
                observationGeneration: observationGeneration
            )
        }
        updateTrackedProbeLifecycle()
    }

    /// 세션별 관찰 순서를 유지하며 사용자·앱이 바꾼 프레임과 예상 조정 경로를 구분.
    @discardableResult
    private func handleTrackedObservation(
        _ quartzFrame: CGRect,
        for key: WindowLiftAvoidance.WindowKey,
        context: WindowLiftAvoidanceContext,
        observationGeneration: UInt64
    ) -> Bool {
        guard let state = states[key], let frames = managedFrames[key] else { return false }
        guard acceptObservation(for: key, generation: observationGeneration) else { return true }

        if frames.kind == .general {
            // 일반 창은 한 번만 크기를 변경하므로 확인된 프레임만 소유. 이후 사용자나 다른 앱의 변경을 보존.
            if case .writing = state, frames.generalWrite?.unverifiedFrame == nil { return true }
            if generalDrag?.key == key && CGEventSource.buttonState(.combinedSessionState, button: .left) {
                return true
            }
            if case let .lifted(session) = state,
                ProcessInfo.processInfo.systemUptime - session.settledAt < WindowLiftAvoidance.globalDetectionInterval
            {
                return true
            }
            if let requested = frames.generalWrite?.unverifiedFrame,
                WindowLiftAvoidance.generalWindowCanRestore(current: quartzFrame, applied: requested)
            {
                frames.generalWrite?.appliedFrame = quartzFrame
                frames.generalWrite?.unverifiedFrame = nil
                if case let .writing(attempt) = state {
                    finishOperation(
                        for: key,
                        generation: attempt.generation,
                        outcome: .write(.completed(quartzFrame, reliftCount: attempt.reliftCount, anomalies: []))
                    )
                }
            }
            let applied =
                frames.generalWrite?.appliedFrame ?? frames.generalWrite?.unverifiedFrame ?? frames.nativeQuartz
            if WindowLiftAvoidance.generalWindowObservation(at: quartzFrame, target: applied, userDraggedWindow: false)
                == .suppress
            {
                clearManagedSession(
                    for: key,
                    cancelWriter: false,
                    reason: "externalGeneralFrame",
                    suppression: .untilNative(userEra: false)
                )
            }
            return true
        }

        let appKitFrame = WindowLiftAvoidance.appKitFrame(
            fromQuartz: quartzFrame,
            primaryScreenHeight: context.primaryScreenHeight
        )
        let classification = WindowLiftAvoidance.frameClassification(
            of: appKitFrame,
            nativeFrame: frames.nativeAppKit,
            targetFrame: frames.targetAppKit
        )
        traceClassification(classification, for: key)

        if case let .writing(attempt) = state,
            validationGenerations[key] == attempt.generation,
            classification == .external
        {
            // 쓰기 전 확대 애니메이션은 CG·AX 재검증에 맡겨 움직이는 후보를 조기에 제외하지 않음.
            return true
        }

        if case .lifted = state, classification == .native {
            guard NSRunningApplication(processIdentifier: key.pid)?.isActive == true,
                hostContexts().contains(context)
            else {
                return true
            }
            if restoreUserFrameIfZoomToggled(for: key, state: state, frames: frames) {
                return true
            }
        }

        let transition = WindowLiftAvoidance.reduce(
            state: state,
            event: .nonMaximizedObserved(
                generation: observationGeneration,
                at: ProcessInfo.processInfo.systemUptime,
                frame: appKitFrame
            )
        )
        let candidate = WindowLiftCGCandidate(
            key: key,
            quartzFrame: WindowLiftAvoidance.quartzFrame(
                fromAppKit: appKitFrame,
                primaryScreenHeight: context.primaryScreenHeight
            )
        )
        apply(
            transition,
            for: candidate,
            context: context,
            operationGeneration: observationGeneration
        )
        return true
    }

    /// 화면별 작업표시줄 표시 상태·영역·연결이 달라지면 기존 창을 모두 복원한 뒤 새 구성에서 다시 탐색.
    private func reconcileContexts(_ contexts: [WindowLiftAvoidanceContext]) {
        guard canMutateSessions() else { return }
        guard contexts != lastContexts else { return }
        observationWatermarks.removeAll()
        clearAllSuppressions()
        scanGeneration &+= 1
        scanTask?.cancel()
        scanTask = nil
        scanInFlight = false
        updatePollTimerLifecycle()

        if !lastContexts.isEmpty {
            restoreSettledWindowsAndClearSessions()
        }
        lastContexts = contexts
    }

    private func handleScanResult(
        _ result: WindowLiftCGScanResult,
        contexts: [WindowLiftAvoidanceContext],
        scanGeneration: UInt64,
        observationGeneration: UInt64
    ) {
        guard scanGeneration == self.scanGeneration else { return }
        scanTask = nil
        scanInFlight = false
        defer { finishEventPollAfterScan() }
        // 메인 큐에 도착한 결과도 권한 중단 이후에는 세션에 반영하지 않음.
        guard canMutateSessions() else { return }
        guard hostContexts() == contexts else { return }
        // 스캔 도중 복원이 시작되면 복원 전 프레임으로 새 조정을 시작하지 않도록 결과를 건너뜀.
        guard restoreTask == nil else { return }

        if let liveWindowKeys = result.liveWindowKeys {
            pruneDeadWindowStates(
                liveWindowKeys: liveWindowKeys,
                observationGeneration: observationGeneration
            )
        }
        let reconciledKeys = reconcileTrackedFrames(
            result.onScreenFrames,
            contexts: contexts,
            observationGeneration: observationGeneration
        )
        rememberUserFrames(result.onScreenFrames, contexts: contexts)

        // 여러 화면에 걸친 창은 면적 기준으로 한 화면에만 배정. 화면 순서대로 처음 조건을 충족한 활성 앱 창을 처리.
        let screenCGFrames = contexts.map(\.screenCGFrame)
        for (index, context) in contexts.enumerated() {
            for candidate in result.candidatesByScreenIndex[index] where !reconciledKeys.contains(candidate.key) {
                guard
                    WindowLiftAvoidance.owningContextIndex(
                        for: candidate.quartzFrame,
                        screenCGFrames: screenCGFrames
                    ) == index
                else { continue }
                if handleScanCandidate(candidate, context: context, observationGeneration: observationGeneration) {
                    return
                }
            }
        }
    }

    /// 후보를 조정하거나 기존 세션에서 처리하면 같은 스캔의 나머지 후보 탐색을 종료.
    private func handleScanCandidate(
        _ candidate: WindowLiftCGCandidate,
        context: WindowLiftAvoidanceContext,
        observationGeneration: UInt64
    ) -> Bool {
        guard pendingRestorations[candidate.key] == nil,
            let app = NSRunningApplication(processIdentifier: candidate.key.pid), app.isActive, !app.isTerminated,
            app.activationPolicy == .regular || app.activationPolicy == .accessory,
            acceptObservation(
                for: candidate.key,
                generation: observationGeneration
            )
        else {
            return false
        }
        let appKitFrame = WindowLiftAvoidance.appKitFrame(
            fromQuartz: candidate.quartzFrame,
            primaryScreenHeight: context.primaryScreenHeight
        )
        let kind = context.geometry.liftKind(for: appKitFrame, modes: modes)
        guard kind != .general || !CGEventSource.buttonState(.combinedSessionState, button: .left) else { return false }
        var detourReturn: (carry: DetourCarry, frames: ManagedFrames)?
        if let suppressed = suppressedFrames[candidate.key] {
            let classification = WindowLiftAvoidance.frameClassification(
                of: appKitFrame,
                nativeFrame: suppressed.nativeAppKit,
                targetFrame: suppressed.targetAppKit
            )
            traceClassification(classification, for: candidate.key)
            // 타일링 앱이 한참 뒤에 일반 창 배치를 되돌려도 같은 창을 계속 재조정하지 않음.
            if suppressed.kind == .general {
                guard let kind, kind != .general else { return false }
            } else {
                guard
                    classification == .native
                        || context.geometry.suppressionReleasesOnNewFrame(
                            appKitFrame,
                            suppressedNative: suppressed.nativeAppKit,
                            userEra: userEraSuppressedKeys.contains(candidate.key),
                            modes: modes
                        )
                else { return false }
            }
            if classification == .native,
                let carry = detourCarries[candidate.key],
                WindowLiftAvoidance.isDetourReturn(
                    clearedAt: carry.clearedAt,
                    at: ProcessInfo.processInfo.systemUptime
                )
            {
                detourReturn = (carry, suppressed)
            }
            clearSuppression(for: candidate.key)
            updatePollTimerLifecycle()
            if traceEnabled {
                logger.info(
                    "lift trace suppression cleared pid=\(candidate.key.pid, privacy: .public) wid=\(candidate.key.cgWindowID, privacy: .public)"
                )
            }
        }
        guard
            let targetFrame = context.geometry.liftTargetFrame(
                for: appKitFrame,
                modes: modes
            )
        else {
            return false
        }

        if let state = states[candidate.key],
            let frames = managedFrames[candidate.key],
            WindowLiftAvoidance.framesMatch(appKitFrame, frames.nativeAppKit),
            restoreUserFrameIfZoomToggled(for: candidate.key, state: state, frames: frames)
        {
            return true
        }

        let operationGeneration = observationGeneration
        let event: WindowLiftAvoidance.Event
        if let detourReturn, states[candidate.key] == nil {
            event = .detourReturnObserved(
                generation: operationGeneration,
                at: ProcessInfo.processInfo.systemUptime,
                nativeFrame: appKitFrame,
                targetFrame: targetFrame,
                standoffRounds: detourReturn.carry.standoffRounds
            )
            // 재시도 한도에 도달해도 창 프레임은 보존. 다음 사용자 조작을 감지해야 보류 해제 가능.
            managedFrames[candidate.key] = detourReturn.frames
        } else {
            event = .maximizedDetected(
                generation: operationGeneration,
                at: ProcessInfo.processInfo.systemUptime,
                nativeFrame: appKitFrame,
                targetFrame: targetFrame
            )
        }
        let transition = WindowLiftAvoidance.reduce(
            state: states[candidate.key] ?? .idle,
            event: event
        )
        apply(
            transition,
            for: candidate,
            context: context,
            operationGeneration: operationGeneration
        )
        return true
    }

    /// 전체 스캔에서도 기존 세션의 관찰부터 처리해 같은 창을 새 후보로 중복 등록하지 않도록 함.
    private func reconcileTrackedFrames(
        _ quartzFrames: [WindowLiftAvoidance.WindowKey: CGRect],
        contexts: [WindowLiftAvoidanceContext],
        observationGeneration: UInt64
    ) -> Set<WindowLiftAvoidance.WindowKey> {
        var reconciled: Set<WindowLiftAvoidance.WindowKey> = []
        for key in Array(states.keys) {
            guard let quartzFrame = quartzFrames[key],
                let context = sessionContexts[key], contexts.contains(context)
            else { continue }
            if handleTrackedObservation(
                quartzFrame,
                for: key,
                context: context,
                observationGeneration: observationGeneration
            ) {
                reconciled.insert(key)
            }
        }
        return reconciled
    }

    /// 창마다 처리한 최신 세대보다 오래된 관찰 제외.
    private func acceptObservation(
        for key: WindowLiftAvoidance.WindowKey,
        generation: UInt64
    ) -> Bool {
        guard generation > (observationWatermarks[key] ?? 0) else { return false }
        observationWatermarks[key] = generation
        return true
    }

    private func apply(
        _ transition: WindowLiftAvoidance.Transition,
        for candidate: WindowLiftCGCandidate,
        context: WindowLiftAvoidanceContext,
        operationGeneration: UInt64
    ) {
        sessionContexts[candidate.key] = context
        if transition.action == .clear {
            // 프레임 변경 시점이 사용자 조작에 해당하는지 세션을 지우기 전에 판단.
            let userEra = WindowLiftAvoidance.externalFrameIsUserEra(
                state: states[candidate.key] ?? .idle,
                at: ProcessInfo.processInfo.systemUptime
            )
            clearManagedSession(
                for: candidate.key,
                cancelWriter: true,
                reason: "reducerClear",
                suppression: userEra ? .untilNative(userEra: true) : .afterAppAnswer
            )
            return
        }
        store(transition.state, for: candidate.key)
        switch transition.action {
        case .none:
            break
        case .clear:
            break
        case let .abandon(reason):
            logger.error(
                "lift abandoned pid=\(candidate.key.pid, privacy: .public) wid=\(candidate.key.cgWindowID, privacy: .public) reason=\(String(describing: reason), privacy: .public)"
            )
        case let .write(targetFrame, rollbackFrame, generation, isRelift):
            guard generation == operationGeneration else { return }
            beginWrite(
                candidate: candidate,
                nativeFrame: rollbackFrame,
                targetFrame: targetFrame,
                context: context,
                generation: generation,
                isRelift: isRelift
            )
        }
    }

    /// 같은 창의 이전 AX 작업을 기다린 뒤 안정된 프레임을 검증하고 새 쓰기 시작.
    private func beginWrite(
        candidate: WindowLiftCGCandidate,
        nativeFrame: CGRect,
        targetFrame: CGRect,
        context: WindowLiftAvoidanceContext,
        generation: UInt64,
        isRelift: Bool
    ) {
        let key = candidate.key
        guard let kind = context.geometry.liftKind(for: nativeFrame, modes: modes),
            case let .writing(attempt) = states[key],
            attempt.generation == generation
        else {
            return
        }
        let nativeQuartz = WindowLiftAvoidance.quartzFrame(
            fromAppKit: nativeFrame,
            primaryScreenHeight: context.primaryScreenHeight
        )
        let targetQuartz = WindowLiftAvoidance.quartzFrame(
            fromAppKit: targetFrame,
            primaryScreenHeight: context.primaryScreenHeight
        )
        let generalWrite = kind == .general ? GeneralWindowWrite() : nil
        managedFrames[key] = ManagedFrames(
            kind: kind,
            generalWrite: generalWrite,
            nativeAppKit: nativeFrame,
            targetAppKit: targetFrame,
            nativeQuartz: nativeQuartz,
            targetQuartz: targetQuartz,
            primaryScreenHeight: context.primaryScreenHeight
        )
        validationGenerations[key] = generation

        let animate = usesAnimatedLift
        let mouseDownCount =
            kind == .general
            ? CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) : nil
        let reader = AXWindowReader()
        var drains = writeDrainTasks.removeValue(forKey: key) ?? []
        if let previousWriter = writeTasks.removeValue(forKey: key) {
            previousWriter.cancel()
            drains.append(previousWriter)
        }
        let task = Task.detached { [weak self] in
            for drain in drains {
                await drain.value
            }
            guard !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    self?.finishOperation(for: key, generation: generation, outcome: .write(.cancelled))
                }
                return
            }

            let mayBegin = await MainActor.run { [weak self] in
                self?.canContinueOperation(
                    for: key,
                    generation: generation,
                    context: context
                ) ?? false
            }
            guard mayBegin, !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    self?.finishOperation(for: key, generation: generation, outcome: .write(.cancelled))
                }
                return
            }

            let detectedAt = ProcessInfo.processInfo.systemUptime
            let validation = await Self.validatedHandle(
                reader: reader,
                candidate: candidate,
                detectedAt: detectedAt,
                requiresMainWindow: kind == .general
            )
            guard !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    self?.finishOperation(for: key, generation: generation, outcome: .write(.cancelled))
                }
                return
            }

            let handle: AXWindowHandle
            switch validation {
            case let .ready(validatedHandle):
                handle = validatedHandle
            case let .transient(stage):
                await MainActor.run { [weak self] in
                    self?.finishOperation(
                        for: key,
                        generation: generation,
                        outcome: .transientValidation(stage)
                    )
                }
                return
            case let .unsupported(stage):
                await MainActor.run { [weak self] in
                    self?.finishOperation(
                        for: key,
                        generation: generation,
                        outcome: .unsupportedValidation(stage)
                    )
                }
                return
            }

            let mayContinue = await MainActor.run { [weak self] in
                self?.canBeginAXWrite(
                    for: key,
                    generation: generation,
                    context: context,
                    mouseDownCount: mouseDownCount
                ) ?? false
            }
            guard mayContinue, !Task.isCancelled else {
                await MainActor.run { [weak self] in
                    self?.finishOperation(for: key, generation: generation, outcome: .write(.cancelled))
                }
                return
            }

            let writer = WindowLiftFrameWriter(
                reader: reader,
                element: handle.element,
                nativeFrame: nativeQuartz,
                targetFrame: targetQuartz,
                primaryScreenHeight: context.primaryScreenHeight,
                messagingTimeout: windowLiftAXMessagingTimeout
            )
            let outcome = await writer.write(kind: kind, animated: animate, initialReliftCount: attempt.reliftCount)
            await MainActor.run { [weak self] in
                if case let .completed(frame, _, _) = outcome { generalWrite?.appliedFrame = frame }
                if case .failed(.verificationUnavailable, _, _, _, _) = outcome, let generalWrite {
                    generalWrite.unverifiedFrame = targetQuartz
                    self?.observationWatermarks[key] = self?.nextGeneration
                }
                self?.finishOperation(for: key, generation: generation, outcome: .write(outcome))
            }
        }
        writeTasks[key] = task
        if isRelift {
            logger.notice(
                "lift relift begin pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) count=\(attempt.reliftCount, privacy: .public)"
            )
        } else if traceEnabled {
            logger.info(
                "lift trace begin pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) generation=\(generation, privacy: .public) animated=\(animate, privacy: .public)"
            )
        }
        updateTrackedProbeLifecycle()
    }

    /// CG·AX 프레임의 안정성, 창 역할, 최소화·전체 화면 상태와 크기 쓰기 권한을 순서대로 확인.
    nonisolated private static func validatedHandle(
        reader: AXWindowReader,
        candidate: WindowLiftCGCandidate,
        detectedAt: TimeInterval,
        requiresMainWindow: Bool
    ) async -> ValidationOutcome {
        let schedule = WindowLiftAvoidance.PollSchedule.standard
        var lastTransientStage: ValidationStage = .handleUnavailable

        for index in schedule.deadlines.indices {
            guard !Task.isCancelled else { return .transient(lastTransientStage) }
            let elapsed = ProcessInfo.processInfo.systemUptime - detectedAt
            if let delay = schedule.remainingDelay(for: index, elapsed: elapsed), delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return .transient(lastTransientStage) }
            guard let confirmedCGFrame = WindowLiftCGWindowProbe.frame(for: candidate.key) else {
                lastTransientStage = .candidateMoved
                continue
            }
            guard
                let handle = reader.captureHandle(
                    forPID: candidate.key.pid,
                    cgWindowID: candidate.key.cgWindowID,
                    messagingTimeout: windowLiftAXMessagingTimeout
                )
            else {
                lastTransientStage = .handleUnavailable
                continue
            }

            let element = handle.element
            guard
                let role = reader.stringAttribute(
                    kAXRoleAttribute as CFString,
                    from: element,
                    maxAttempts: 1
                )
            else {
                lastTransientStage = .roleUnavailable
                continue
            }
            guard role == (kAXWindowRole as String) else { return .unsupported(.unsupportedRole) }
            if requiresMainWindow {
                let subrole = reader.stringAttribute(kAXSubroleAttribute as CFString, from: element, maxAttempts: 1)
                guard AXTaskbarWindowRules.isMainWindow(role: role, subrole: subrole, bounds: confirmedCGFrame)
                else { return .unsupported(.unsupportedRole) }
            }
            if reader.boolAttribute("AXFullScreen" as CFString, from: element, maxAttempts: 1) == true {
                guard index == schedule.deadlines.index(before: schedule.deadlines.endIndex) else {
                    lastTransientStage = .fullscreen
                    continue
                }
                return .unsupported(.fullscreen)
            }
            if reader.boolAttribute(
                kAXMinimizedAttribute as CFString,
                from: element,
                maxAttempts: 1
            ) == true {
                guard index == schedule.deadlines.index(before: schedule.deadlines.endIndex) else {
                    lastTransientStage = .minimized
                    continue
                }
                return .unsupported(.minimized)
            }
            guard
                let confirmedAXFrame = reader.frame(
                    of: element,
                    messagingTimeout: windowLiftAXMessagingTimeout
                )
            else {
                lastTransientStage = .frameUnavailable
                continue
            }

            switch reader.frameSettableStatus(
                of: element,
                messagingTimeout: windowLiftAXMessagingTimeout
            ).size {
            case .settable:
                break
            case .notSettable:
                return .unsupported(.sizeNotSettable)
            case .unread:
                lastTransientStage = .capabilityUnavailable
                continue
            }

            guard
                WindowLiftAvoidance.samplesAreStable(
                    initialCGFrame: candidate.quartzFrame,
                    confirmedCGFrame: confirmedCGFrame,
                    confirmedAXFrame: confirmedAXFrame
                )
            else {
                lastTransientStage =
                    WindowLiftAvoidance.samplesAreStable(
                        confirmedCGFrame,
                        comparedTo: candidate.quartzFrame
                    ) ? .frameMismatch : .candidateMoved
                continue
            }

            // 처음에는 기준값만 수집. 감지 후 100ms 이상 지난 CG·AX 표본이 모두 일치할 때 쓰기 허용.
            guard index > schedule.deadlines.startIndex else {
                lastTransientStage = .frameMismatch
                continue
            }
            return .ready(handle)
        }
        return .transient(lastTransientStage)
    }

    private func canContinueOperation(
        for key: WindowLiftAvoidance.WindowKey,
        generation: UInt64,
        context: WindowLiftAvoidanceContext
    ) -> Bool {
        guard hostContexts().contains(context),
            NSRunningApplication(processIdentifier: key.pid)?.isActive == true,
            case let .writing(attempt) = states[key],
            attempt.generation == generation
        else {
            return false
        }
        return true
    }

    /// 검증 도중 일반 창에서 새 클릭이 생겼거나 작업 세대가 바뀐 경우 AX 쓰기를 시작하지 않음.
    private func canBeginAXWrite(
        for key: WindowLiftAvoidance.WindowKey,
        generation: UInt64,
        context: WindowLiftAvoidanceContext,
        mouseDownCount: UInt32?
    ) -> Bool {
        if let mouseDownCount {
            guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
                CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) == mouseDownCount
            else { return false }
        }
        guard validationGenerations[key] == generation else { return false }
        validationGenerations.removeValue(forKey: key)
        return canContinueOperation(for: key, generation: generation, context: context)
    }

    /// 현재 세대의 결과만 반영하고 화면 반응에 따라 세션 유지·종료·재조정 보류를 결정.
    private func finishOperation(
        for key: WindowLiftAvoidance.WindowKey,
        generation: UInt64,
        outcome: OperationOutcome
    ) {
        guard canMutateSessions() else {
            // 권한 확인 중에 끝난 쓰기는 대기 목록으로 옮기고 세션 기록은 보존.
            if let writer = writeTasks.removeValue(forKey: key) { pendingDrains.append(writer) }
            return
        }
        guard case let .writing(attempt) = states[key], attempt.generation == generation else {
            return
        }
        if validationGenerations[key] == generation {
            validationGenerations.removeValue(forKey: key)
        }
        writeTasks.removeValue(forKey: key)
        let finishedAt = ProcessInfo.processInfo.systemUptime

        switch outcome {
        case .write(.cancelled):
            clearManagedSession(for: key, cancelWriter: false, reason: "cancelled")

        case let .transientValidation(stage):
            logger.notice(
                "lift validation transient pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) stage=\(stage.rawValue, privacy: .public)"
            )
            // 검증 단계에서는 창을 쓰지 않았으므로 새 기준 프레임으로 다시 탐색. 앱과의 반복 조정 횟수는 유지.
            clearManagedSession(
                for: key,
                cancelWriter: false,
                reason: stage.rawValue,
                suppression: attempt.standoffRounds > 0 ? .afterAppAnswer : .none
            )

        case let .unsupportedValidation(stage):
            let transition = WindowLiftAvoidance.reduce(
                state: states[key] ?? .idle,
                event: .writeFailed(
                    generation: generation,
                    at: finishedAt,
                    reliftCount: attempt.reliftCount
                )
            )
            store(transition.state, for: key)
            logger.error(
                "lift validation unsupported pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) stage=\(stage.rawValue, privacy: .public)"
            )

        case let .write(.externalFrame(actualQuartzFrame, anomalies)):
            logWriteAnomalies(anomalies, for: key, terminal: false)
            if let frames = managedFrames[key] {
                let actualAppKit = WindowLiftAvoidance.appKitFrame(
                    fromQuartz: actualQuartzFrame,
                    primaryScreenHeight: frames.primaryScreenHeight
                )
                traceClassification(
                    WindowLiftAvoidance.frameClassification(
                        of: actualAppKit,
                        nativeFrame: frames.nativeAppKit,
                        targetFrame: frames.targetAppKit
                    ),
                    for: key
                )
                if traceEnabled {
                    logger.info(
                        "lift trace preserve external pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) frame=\(String(describing: actualAppKit), privacy: .public)"
                    )
                }
            }
            // 쓰기가 진행되는 동안 관찰한 외부 변경은 앱의 응답으로 분류.
            clearManagedSession(
                for: key,
                cancelWriter: false,
                reason: "externalFrame",
                suppression: .afterAppAnswer
            )

        case let .write(.reliftLimitReached(_, reliftCount, anomalies)):
            logWriteAnomalies(anomalies, for: key, terminal: true)
            let transition = WindowLiftAvoidance.reduce(
                state: states[key] ?? .idle,
                event: .reliftLimitReached(
                    generation: generation,
                    at: finishedAt,
                    reliftCount: reliftCount
                )
            )
            store(transition.state, for: key)
            logger.error(
                "lift abandoned pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) reason=reliftLimitReached count=\(reliftCount, privacy: .public)"
            )

        case let .write(.failed(reason, rollback, progress, reliftCount, anomalies)):
            logWriteAnomalies(anomalies, for: key, terminal: true)
            let transition = WindowLiftAvoidance.reduce(
                state: states[key] ?? .idle,
                event: .writeFailed(
                    generation: generation,
                    at: finishedAt,
                    reliftCount: reliftCount
                )
            )
            store(transition.state, for: key)
            logger.error(
                "lift write failed pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) progress=\(progress, format: .fixed(precision: 3), privacy: .public) reason=\(String(describing: reason), privacy: .public) rollback=\(String(describing: rollback), privacy: .public)"
            )

        case let .write(.completed(actualQuartzFrame, reliftCount, anomalies)):
            logWriteAnomalies(anomalies, for: key, terminal: false)
            guard let frames = managedFrames[key] else { return }
            if frames.kind == .general {
                observationWatermarks[key] = nextGeneration
            }
            let actualAppKit = WindowLiftAvoidance.appKitFrame(
                fromQuartz: actualQuartzFrame,
                primaryScreenHeight: frames.primaryScreenHeight
            )
            let transition = WindowLiftAvoidance.reduce(
                state: states[key] ?? .idle,
                event: .writeFinished(
                    generation: generation,
                    at: finishedAt,
                    actualFrame: actualAppKit,
                    reliftCount: reliftCount
                )
            )
            store(transition.state, for: key)
            if reliftCount > attempt.reliftCount {
                logger.notice(
                    "lift relift completed pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) count=\(reliftCount, privacy: .public)"
                )
            }
            if !WindowLiftAvoidance.framesMatch(actualAppKit, frames.targetAppKit) {
                logger.error(
                    "lift verification mismatch pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public)"
                )
            }
        }
        updateTrackedProbeLifecycle()
    }

    private func logWriteAnomalies(
        _ anomalies: [WindowLiftFrameWriter.Anomaly],
        for key: WindowLiftAvoidance.WindowKey,
        terminal: Bool
    ) {
        for anomaly in anomalies.prefix(4) {
            let progress = String(format: "%.3f", anomaly.progress)
            let message =
                "lift animation anomaly pid=\(key.pid) wid=\(key.cgWindowID) progress=\(progress) reason=\(String(describing: anomaly.reason)) decision=\(String(describing: anomaly.decision)) rollback=\(String(describing: anomaly.rollback))"
            if terminal {
                logger.error("\(message, privacy: .public)")
            } else {
                logger.notice("\(message, privacy: .public)")
            }
        }
    }

    private func cancelWrites(except activePID: pid_t?) {
        for (key, task) in writeTasks where key.pid != activePID {
            task.cancel()
        }
    }

    private func removeStates(forPID pid: pid_t) {
        let keys = Set(states.keys).union(suppressedFrames.keys).filter { $0.pid == pid }
        for key in keys {
            clearManagedSession(for: key, cancelWriter: true, reason: "applicationTerminated")
        }
    }

    private func pruneDeadWindowStates(
        liveWindowKeys: Set<WindowLiftAvoidance.WindowKey>,
        observationGeneration: UInt64
    ) {
        let deadKeys = WindowLiftAvoidance.prunableDeadWindowKeys(
            tracked: Set(states.keys).union(suppressedFrames.keys),
            live: liveWindowKeys,
            observationGeneration: observationGeneration,
            observationWatermarks: observationWatermarks
        )
        for key in deadKeys {
            observationWatermarks[key] = observationGeneration
            clearManagedSession(for: key, cancelWriter: true, reason: "deadWindowPrune")
        }
    }

    /// 설정에서 꺼진 창 종류만 복원 큐로 넘겨 나머지 종류의 조정 상태를 유지.
    private func restoreDisabledKinds() {
        func isDisabled(_ frames: ManagedFrames) -> Bool {
            frames.kind == .general ? !generalWindowsEnabled : !isEnabledBySetting
        }
        var drains: [Task<Void, Never>] = []
        for (key, frames) in managedFrames where isDisabled(frames) {
            queueRestoration(frames, for: key)
            clearManagedSession(for: key, cancelWriter: true, reason: "windowKindDisabled")
            drains += writeDrainTasks.removeValue(forKey: key) ?? []
        }
        for (key, frames) in suppressedFrames where isDisabled(frames) { clearSuppression(for: key) }
        launchRestoreTask(cancelledWrites: drains)
    }

    /// 적용·확인 대기 중인 일반 창 쓰기를 원래 프레임과 함께 복원 큐에 보존.
    private func queueRestoration(_ frames: ManagedFrames, for key: WindowLiftAvoidance.WindowKey) {
        if frames.kind == .general, frames.generalWrite?.appliedFrame == nil,
            frames.generalWrite?.unverifiedFrame == nil
        {
            // 검증을 마치고 실제 쓰기를 시작한 창은 기존 작업이 끝난 뒤 적용 여부 확인.
            guard case .writing = states[key], validationGenerations[key] == nil else { return }
        }
        pendingRestorations[key] = PendingRestoration(
            frames: frames,
            processStart: ProcessLiveness.startTime(pid: key.pid)
        )
    }

    private func restoreSettledWindowsAndClearSessions() {
        guard canMutateSessions() else { return }

        let cancelledWrites = Array(writeTasks.values) + writeDrainTasks.values.flatMap { $0 }
        for task in cancelledWrites { task.cancel() }
        writeTasks.removeAll()
        writeDrainTasks.removeAll()

        // 먼저 복원 큐에 등록해 도중에 권한이 사라져도 원래 창 프레임 보존.
        for (key, state) in states {
            guard let frames = managedFrames[key] else { continue }
            switch state {
            case .writing, .lifted, .abandoned:
                queueRestoration(frames, for: key)
            case .idle:
                break
            }
        }

        states.removeAll()
        sessionContexts.removeAll()
        managedFrames.removeAll()
        clearAllSuppressions()
        observationWatermarks.removeAll()
        validationGenerations.removeAll()
        lastTraceClassifications.removeAll()
        stopTrackedProbe()
        launchRestoreTask(cancelledWrites: cancelledWrites)
    }

    /// 취소한 쓰기를 기다린 뒤 복원 큐 처리. 복원 중에는 전체 탐색과 개별 창 감시 일시 중지.
    private func launchRestoreTask(cancelledWrites: [Task<Void, Never>]) {
        pendingDrains.append(contentsOf: cancelledWrites)
        guard !pendingRestorations.isEmpty || !pendingDrains.isEmpty, restoreTask == nil else {
            updatePollTimerLifecycle()
            return
        }

        let drains = pendingDrains
        pendingDrains.removeAll()
        restoreGeneration &+= 1
        let generation = restoreGeneration
        let items = pendingRestorations
        let animate = usesAnimatedLift
        let trace = traceEnabled
        restoreTask = Task.detached { [weak self] in
            // 이미 시작된 AX 호출은 취소 후에도 끝날 수 있으므로 이전 쓰기와 롤백이 마칠 때까지 대기.
            for task in drains { await task.value }

            let reader = AXWindowReader()
            await WindowLiftAvoidance.drainRestorations(
                for: Set(items.keys),
                mouseIsDown: { CGEventSource.buttonState(.combinedSessionState, button: .left) }
            ) { [weak self] keys in
                let liveWindowKeys = WindowLiftCGWindowProbe.liveWindowKeys()
                var deferred: [WindowLiftAvoidance.WindowKey: WindowLiftAvoidance.RestoreOutcome] = [:]
                for key in keys {
                    guard let request = items[key] else { continue }
                    guard !Task.isCancelled else { break }
                    let outcome = await Self.restoreOne(
                        key: key,
                        request: request,
                        reader: reader,
                        liveWindowKeys: liveWindowKeys,
                        animated: animate,
                        trace: trace
                    )
                    guard outcome == .handled || outcome == .restored else {
                        deferred[key] = outcome
                        continue
                    }
                    await MainActor.run { [weak self] in
                        guard let self, self.restoreGeneration == generation, self.pendingRestorations[key] === request
                        else { return }
                        self.pendingRestorations.removeValue(forKey: key)
                        if outcome == .restored, let userFrame = request.userFrame {
                            // 한두 포인트의 적용 오차가 다음 복원에 누적되지 않도록 요청한 프레임을 기억.
                            self.userFrames[key] = WindowLiftAvoidance.UserFrameMemory(
                                confirmed: WindowLiftAvoidance.appKitFrame(
                                    fromQuartz: userFrame,
                                    primaryScreenHeight: request.frames.primaryScreenHeight
                                ),
                                at: ProcessInfo.processInfo.systemUptime
                            )
                            if self.traceEnabled {
                                self.logger.info(
                                    "lift trace user frame pinned pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public)"
                                )
                            }
                        }
                    }
                }
                return deferred
            }
            await MainActor.run { [weak self] in
                guard let self, self.restoreGeneration == generation else { return }
                self.restoreTask = nil
                // 현재 복원 도중 추가된 사용자 프레임이나 쓰기 작업은 다음 차례에 처리.
                if !self.pendingDrains.isEmpty
                    || self.pendingRestorations.contains(where: { items[$0.key] !== $0.value })
                {
                    self.launchRestoreTask(cancelledWrites: [])
                    return
                }
                self.updatePollTimerLifecycle()
                if self.isEnabled { self.poll() }
            }
        }
        updatePollTimerLifecycle()
    }

    // MARK: - 사용자 창 확대·복원

    /// 창 감시 주기마다 왼쪽 버튼 누름 횟수를 읽어 이중 클릭 간격 안에 발생한 두 번의 누름 감지.
    private func sampleClicks() {
        let count = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        guard
            let click = clickSampler.sample(
                count: count,
                location: NSEvent.mouseLocation,
                at: ProcessInfo.processInfo.systemUptime,
                doubleClickInterval: NSEvent.doubleClickInterval + Self.trackedProbeInterval
            )
        else { return }
        lastDoubleClick = click
        if traceEnabled {
            logger.info(
                "lift trace double-click x=\(click.location.x, privacy: .public) y=\(click.location.y, privacy: .public)"
            )
        }
    }

    /// 세션·복원 대상 밖의 안정된 일반 프레임을 기억하고 화면에서 사라진 창의 기록 정리.
    private func rememberUserFrames(
        _ quartzFrames: [WindowLiftAvoidance.WindowKey: CGRect],
        contexts: [WindowLiftAvoidanceContext]
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let screenCGFrames = contexts.map(\.screenCGFrame)
        userFrames = userFrames.filter {
            quartzFrames[$0.key] != nil || states[$0.key] != nil || pendingRestorations[$0.key] != nil
        }
        for (key, quartzFrame) in quartzFrames {
            guard states[key] == nil,
                pendingRestorations[key] == nil,
                let index = WindowLiftAvoidance.owningContextIndex(
                    for: quartzFrame,
                    screenCGFrames: screenCGFrames
                )
            else { continue }
            let context = contexts[index]
            let frame = WindowLiftAvoidance.appKitFrame(
                fromQuartz: quartzFrame,
                primaryScreenHeight: context.primaryScreenHeight
            )
            guard
                !context.geometry.isLiftEligible(
                    frame,
                    modes: .init(maximized: true, tiles: includesTiles, general: false)
                )
            else { continue }
            let before = userFrames[key]?.confirmed
            let candidateBefore = userFrames[key]?.candidate
            if userFrames[key] == nil {
                userFrames[key] = WindowLiftAvoidance.UserFrameMemory(frame: frame, at: now)
            } else {
                userFrames[key]?.observe(frame, at: now)
            }
            if traceEnabled, userFrames[key]?.candidate != candidateBefore {
                logger.info(
                    "lift trace user frame candidate pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) was=\(String(describing: candidateBefore), privacy: .public) now=\(String(describing: frame), privacy: .public)"
                )
            }
            if traceEnabled, let after = userFrames[key]?.confirmed, after != before {
                logger.info(
                    "lift trace user frame confirmed pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) frame=\(String(describing: after), privacy: .public)"
                )
            }
        }
    }

    /// 조정 완료 후 제목 영역을 이중 클릭해 다시 최대화되면 이전 사용자 크기로 복원. 조정 중의 첫 최대화 클릭은 제외.
    private func restoreUserFrameIfZoomToggled(
        for key: WindowLiftAvoidance.WindowKey,
        state: WindowLiftAvoidance.SessionState,
        frames: ManagedFrames
    ) -> Bool {
        guard frames.kind != .general, case let .lifted(session) = state,
            WindowLiftAvoidance.isUserZoomToggle(
                lastDoubleClick,
                liftedFrame: frames.targetAppKit,
                settledAt: session.settledAt,
                at: ProcessInfo.processInfo.systemUptime
            )
        else {
            return false
        }
        lastDoubleClick = nil
        guard let userFrame = userFrames[key]?.confirmed else {
            if traceEnabled {
                logger.info(
                    "lift trace zoom toggle without a user frame pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public)"
                )
            }
            return false
        }
        restoreUserFrame(userFrame, for: key, frames: frames)
        return true
    }

    /// 최대화 전 사용자 프레임을 복원 큐로 보내 쓰기가 끝나기 전 같은 창의 재조정 방지.
    private func restoreUserFrame(
        _ userFrame: CGRect,
        for key: WindowLiftAvoidance.WindowKey,
        frames: ManagedFrames
    ) {
        guard canMutateSessions() else { return }
        clearManagedSession(for: key, cancelWriter: true, reason: "userZoomToggle")
        let cancelledWrites = writeDrainTasks.removeValue(forKey: key) ?? []
        pendingRestorations[key] = PendingRestoration(
            frames: frames,
            processStart: ProcessLiveness.startTime(pid: key.pid),
            userFrame: WindowLiftAvoidance.quartzFrame(
                fromAppKit: userFrame,
                primaryScreenHeight: frames.primaryScreenHeight
            )
        )
        logger.notice(
            "lift user zoom toggle pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) restore=\(String(describing: userFrame), privacy: .public)"
        )
        launchRestoreTask(cancelledWrites: cancelledWrites)
    }

    /// 복원 직전에 프로세스 시작 시각, CG 창 ID, 현재 프레임을 확인해 다른 프로세스나 사용자가 변경한 창 보호.
    nonisolated private static func restoreOne(
        key: WindowLiftAvoidance.WindowKey,
        request: PendingRestoration,
        reader: AXWindowReader,
        liveWindowKeys: Set<WindowLiftAvoidance.WindowKey>?,
        animated: Bool,
        trace: Bool
    ) async -> WindowLiftAvoidance.RestoreOutcome {
        if let expected = request.processStart {
            guard let current = ProcessLiveness.startTime(pid: key.pid),
                current.tv_sec == expected.tv_sec,
                current.tv_usec == expected.tv_usec
            else {
                return .handled
            }
        }
        if liveWindowKeys?.contains(key) == false { return .handled }
        let frames = request.frames
        var applied = await frames.generalWrite?.appliedFrame
        let unverified = await frames.generalWrite?.unverifiedFrame
        if frames.kind == .general, applied == nil, unverified == nil { return .handled }

        let mouseDownCount =
            frames.kind == .general
            ? CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) : nil
        guard
            let handle = reader.captureHandle(
                forPID: key.pid,
                cgWindowID: key.cgWindowID,
                messagingTimeout: windowLiftAXMessagingTimeout
            ),
            let currentAXFrame = reader.frame(
                of: handle.element,
                messagingTimeout: windowLiftAXMessagingTimeout
            )
        else {
            // 권한이나 AX 응답 문제로 읽을 수 없으면 현재 프레임을 유지하고 재시도 대상으로 반환.
            return .unreachable
        }

        if let unverified, applied == nil {
            guard WindowLiftAvoidance.generalWindowCanRestore(current: currentAXFrame, applied: unverified) else {
                return .handled
            }
            applied = currentAXFrame
            await MainActor.run {
                frames.generalWrite?.appliedFrame = currentAXFrame
                frames.generalWrite?.unverifiedFrame = nil
            }
        }

        if let applied {
            guard WindowLiftAvoidance.generalWindowCanRestore(current: currentAXFrame, applied: applied) else {
                return .handled
            }
            guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
                CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) == mouseDownCount
            else { return .waitingForMouseRelease }
            guard !Task.isCancelled else { return .unreachable }
            let result = reader.setSize(
                frames.nativeQuartz.size,
                for: handle.element,
                messagingTimeout: windowLiftAXMessagingTimeout,
                verificationTolerance: 0.5,
                onlyIfCurrentMatches: applied,
                preWriteCheck: {
                    !Task.isCancelled
                        && !CGEventSource.buttonState(.combinedSessionState, button: .left)
                        && CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                            == mouseDownCount
                }
            )
            switch result {
            case .success, .failure(reason: .initialFrameMismatch, rollback: _):
                return .handled
            case let .failure(reason: .verificationMismatch(_, actual), rollback: _):
                // 적용된 프레임이 남은 경우에만 다시 복원. 다른 크기로 바뀐 창은 앱이나 사용자의 변경으로 처리.
                return WindowLiftAvoidance.generalWindowCanRestore(current: actual, applied: applied)
                    ? .unreachable : .handled
            case .failure:
                return .unreachable
            }
        }

        let userFrame = request.userFrame
        let target = userFrame ?? frames.nativeQuartz
        var progress: WindowLiftAvoidance.FrameRestoreProgress
        if var checkpoint = await request.progress {
            guard checkpoint.observe(currentAXFrame) else { return .handled }
            progress = checkpoint
        } else {
            let current = WindowLiftAvoidance.appKitFrame(
                fromQuartz: currentAXFrame,
                primaryScreenHeight: frames.primaryScreenHeight
            )
            if !WindowLiftAvoidance.framesMatch(currentAXFrame, target),
                WindowLiftAvoidance.frameClassification(
                    of: current,
                    nativeFrame: frames.nativeAppKit,
                    targetFrame: frames.targetAppKit
                ) == .external
            {
                return .handled
            }
            progress = .init(from: currentAXFrame, to: target)
        }

        let outcome = await progress.restore(animated: userFrame != nil && animated) { frame, expected in
            switch reader.setFrame(
                frame,
                for: handle.element,
                messagingTimeout: windowLiftAXMessagingTimeout,
                verificationTolerance: WindowLiftAvoidance.verificationTolerance,
                onlyIfCurrentMatches: expected
            ) {
            case let .success(actual):
                return .applied(actual)
            case let .failure(.initialFrameMismatch(_, actual), _):
                return .notWritten(current: actual)
            case let .failure(.verificationMismatch(_, actual), _):
                return .unverified(current: actual)
            case .failure(.writeFailed, _), .failure(.verificationUnavailable, _):
                return .unverified(current: nil)
            case .failure:
                return .notWritten(current: nil)
            }
        }
        let finished = progress
        await MainActor.run { request.progress = finished }
        if trace, userFrame != nil {
            restoreLogger.info(
                "lift user zoom restore pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) reached=\(finished.reachedTarget, privacy: .public) outcome=\(String(describing: outcome), privacy: .public)"
            )
        }
        return outcome
    }

    private func store(
        _ state: WindowLiftAvoidance.SessionState,
        for key: WindowLiftAvoidance.WindowKey
    ) {
        let previous = states[key] ?? .idle
        if state == .idle {
            states.removeValue(forKey: key)
            lastTraceClassifications.removeValue(forKey: key)
        } else {
            states[key] = state
        }
        if case let .abandoned(session) = state {
            if case .abandoned = previous {} else { recordStop(session.reason, for: key) }
        }
        if traceEnabled, traceLabel(for: previous) != traceLabel(for: state) {
            let previousLabel = traceLabel(for: previous)
            let stateLabel = traceLabel(for: state)
            logger.info(
                "lift trace transition pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) from=\(previousLabel, privacy: .public) to=\(stateLabel, privacy: .public)"
            )
        }
        updateTrackedProbeLifecycle()
        updatePollTimerLifecycle()
    }

    /// 포기 상태에 들어간 시점마다 원인을 한 번만 기록.
    private func recordStop(_ reason: WindowLiftAvoidance.AbandonReason, for key: WindowLiftAvoidance.WindowKey) {
        let screen = sessionContexts[key].flatMap { context in
            NSScreen.screens.first { $0.frame == context.geometry.screenFrame }
        }.map { screen -> IssueScreen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            return IssueScreen(
                width: Int(screen.frame.width),
                height: Int(screen.frame.height),
                scale: Double(screen.backingScaleFactor),
                builtIn: number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 } ?? false
            )
        }
        let stopReason: IssueLiftStopReason = reason == .writeFailed ? .didNotApply : .reverted
        IssueLog.shared.record(
            IssueEvent.windowLiftStopped(reason: stopReason, screen: screen),
            bundleID: NSRunningApplication(processIdentifier: key.pid)?.bundleIdentifier
        )
    }

    /// 세션 종료 뒤 도착하는 이전 관찰을 막고 요청 사유에 맞춰 재조정 보류 기록을 갱신.
    private func clearManagedSession(
        for key: WindowLiftAvoidance.WindowKey,
        cancelWriter: Bool,
        reason: String,
        suppression: SuppressionRequest = .none
    ) {
        guard canMutateSessions() else {
            // 권한이 불확실하면 쓰기 작업만 분리하고 세션·복원 데이터 유지.
            if let writer = writeTasks.removeValue(forKey: key) {
                if cancelWriter { writer.cancel() }
                pendingDrains.append(writer)
            }
            return
        }
        if cancelWriter, let writer = writeTasks.removeValue(forKey: key) {
            writer.cancel()
            writeDrainTasks[key, default: []].append(writer)
        } else {
            writeTasks.removeValue(forKey: key)
        }
        observationWatermarks[key] = max(
            observationWatermarks[key] ?? 0,
            nextGeneration
        )
        validationGenerations.removeValue(forKey: key)
        let previous = states.removeValue(forKey: key)
        let frames = managedFrames.removeValue(forKey: key)
        switch (suppression, frames) {
        case let (.untilNative(userEra), frames?):
            setSuppression(frames, userEra: userEra, detourCarry: nil, for: key)
        case let (.afterAppAnswer, frames?):
            let carry = DetourCarry(
                standoffRounds: previous.map(Self.standoffRounds(of:)) ?? 0,
                clearedAt: ProcessInfo.processInfo.systemUptime
            )
            setSuppression(frames, userEra: false, detourCarry: carry, for: key)
        default:
            clearSuppression(for: key)
        }
        lastTraceClassifications.removeValue(forKey: key)
        if traceEnabled, previous != nil {
            logger.info(
                "lift trace clear pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) reason=\(reason, privacy: .public)"
            )
        }
        updateTrackedProbeLifecycle()
        updatePollTimerLifecycle()
    }

    private func setSuppression(
        _ frames: ManagedFrames,
        userEra: Bool,
        detourCarry: DetourCarry?,
        for key: WindowLiftAvoidance.WindowKey
    ) {
        suppressedFrames[key] = frames
        if userEra {
            userEraSuppressedKeys.insert(key)
        } else {
            userEraSuppressedKeys.remove(key)
        }
        detourCarries[key] = userEra ? nil : detourCarry
    }

    private func clearSuppression(for key: WindowLiftAvoidance.WindowKey) {
        suppressedFrames.removeValue(forKey: key)
        userEraSuppressedKeys.remove(key)
        detourCarries.removeValue(forKey: key)
    }

    private func clearAllSuppressions() {
        suppressedFrames.removeAll()
        userEraSuppressedKeys.removeAll()
        detourCarries.removeAll()
    }

    private static func standoffRounds(of state: WindowLiftAvoidance.SessionState) -> Int {
        switch state {
        case .idle: return 0
        case let .writing(attempt): return attempt.standoffRounds
        case let .lifted(session): return session.standoffRounds
        case let .abandoned(session): return session.standoffRounds
        }
    }

    private func traceClassification(
        _ classification: WindowLiftAvoidance.FrameClassification,
        for key: WindowLiftAvoidance.WindowKey
    ) {
        guard traceEnabled, lastTraceClassifications[key] != classification else { return }
        lastTraceClassifications[key] = classification
        logger.info(
            "lift trace classify pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) frame=\(String(describing: classification), privacy: .public)"
        )
    }

    private func traceLabel(for state: WindowLiftAvoidance.SessionState) -> String {
        switch state {
        case .idle:
            return "idle"
        case let .writing(attempt):
            return "writing(reliftCount:\(attempt.reliftCount))"
        case let .lifted(session):
            return "lifted(reliftCount:\(session.reliftCount))"
        case let .abandoned(session):
            return "abandoned(reason:\(String(describing: session.reason)),reliftCount:\(session.reliftCount))"
        }
    }
}
