import AppKit
import Combine
import CoreGraphics
import Foundation
import os

/// 작업표시줄의 일반 상태와 분리해 갱신하는 진단용 피드백·관측 상태.
@MainActor
final class DebugRuntimeState: ObservableObject {
    @Published private(set) var feedbackEntriesByWindowID: [String: IntentFeedbackState.Entry] = [:]
    @Published private(set) var observationStatusText: String = String(localized: "Starting…")

    func setFeedbackEntries(_ entries: [String: IntentFeedbackState.Entry]) {
        guard entries != feedbackEntriesByWindowID else { return }
        feedbackEntriesByWindowID = entries
    }

    func setObservationStatusText(_ text: String) {
        guard text != observationStatusText else { return }
        observationStatusText = text
    }
}

/// 창 추적·사용자 의도·실행 결과를 연결하고 UI에 필요한 상태 게시.
@MainActor
final class AppRuntime: ObservableObject {
    @Published private(set) var snapshot: DockSnapshot = .empty
    @Published private(set) var hiddenDesktopWindowIDs: Set<String> = []
    @Published private(set) var hasRequiredPermissions: Bool = false
    let debugState: DebugRuntimeState
    /// UI와 전환 계획이 공유하는 예측 상태. 스냅샷에서 확인되거나 제한 시간이 지나면 해제.
    @Published private(set) var optimisticStatesByWindowID: [String: OptimisticWindowState] = [:]
    /// 제목 변경이 안정될 때까지 작업 레이블에만 적용하는 임시 제목. 툴팁과 메뉴는 원래 제목을 사용.
    @Published private(set) var heldLabelTitlesByChipID: [String: String] = [:]
    private var titleSettle = WindowTitleSettle()
    private var titleSettleTimer: Timer?
    private let titleSettleEnabled = DebugSwitch.titleSettle.isEnabled(in: ProcessInfo.processInfo.environment)
    /// 창 없는 앱을 다른 화면으로 옮긴 위치를 세션 동안 보관. 실제 창이 생기면 그 창의 화면이 우선.
    @Published private(set) var noWindowHomeByBundle: [String: String] = [:]
    private static let displayTraceEnabled = DebugSwitch.displayTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    private let displayTraceLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "display-trace")
    /// 프로세스 출현만으로 실행 완료를 확정하지 않는 앱 실행 대기 집합.
    /// 일반 앱은 실제 창, 메뉴 막대 앱은 실행 완료와 안정된 정책 확인 후 해제. 실패·20초 만료도 해제 조건.
    @Published private(set) var launchingBundleIDs: Set<String> = []

    private lazy var appLauncher = AppLaunchController(
        snapshot: { [weak self] in self?.snapshot ?? .empty },
        onLaunchingChanged: { [weak self] ids in
            guard let self, self.launchingBundleIDs != ids else { return }
            self.launchingBundleIDs = ids
        }
    )

    private let tracker: AppTracker

    func diagnosticApps() -> [AppEntry] { tracker.diagnosticApps() }
    var diagnosticAdmissions: [pid_t: DiagnosticAdmissionRecord] { tracker.lastAdmissionVerdictByPID }
    private let displayTableProvider: @MainActor () -> WindowDisplayAttribution.Table
    private let intentPipeline = IntentPipeline()
    private lazy var actionExecutor = PlatformActionExecutor { [weak self] pid, windowID in
        Task { @MainActor [weak self] in
            self?.recoverRestoredWindow(pid: pid, windowID: windowID)
        }
    }
    private let isAccessibilityTrusted: () -> Bool
    private var snapshotSubscription: AnyCancellable?
    private var desktopFilterSubscription: AnyCancellable?
    private var suspendedDesktopMoves = SuspendedWindowDesktopMoves()
    private let displayMoves = WindowDisplayMoveQueue()
    private let desktopSpaceQueue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).desktop-spaces")
    private var feedbackTimer: Timer?
    private var startedAt: Date?

    private let debugSnapshotLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "debug-snapshot")
    private let chipProbeLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "ChipProbe")
    private static let chipProbeEnabled = DebugSwitch.chipProbe.isEnabled(in: ProcessInfo.processInfo.environment)
    /// 최소화 직후의 활성화 지연과 최소화 시각 기록을 함께 제어.
    private static let settleGateEnabled = DebugSwitch.minimizeSettleGate.isEnabled(
        in: ProcessInfo.processInfo.environment
    )
    /// 다른 창이 전면에 오는 도중 예측 상태에 유예 시간을 적용할지 결정.
    private static let handoffActiveGraceEnabled = DebugSwitch.handoffActiveGrace.isEnabled(
        in: ProcessInfo.processInfo.environment
    )
    /// 창을 숨기거나 최소화할 때 다음 활성 창을 예측할지 결정.
    private static let handoffActivePredictionEnabled = DebugSwitch.handoffActivePrediction.isEnabled(
        in: ProcessInfo.processInfo.environment
    )

    init(
        inventoryLog: WindowInventoryAnomalyLog = WindowInventoryAnomalyLog(),
        debugState: DebugRuntimeState? = nil,
        displayTableProvider: @escaping @MainActor () -> WindowDisplayAttribution.Table = {
            DisplayIdentity.attributionTable()
        },
        isAccessibilityTrusted: @escaping () -> Bool = { PermissionService().hasRequiredPermissions() }
    ) {
        tracker = AppTracker(inventoryLog: inventoryLog, displayTableProvider: displayTableProvider)
        self.displayTableProvider = displayTableProvider
        self.debugState = debugState ?? DebugRuntimeState()
        self.isAccessibilityTrusted = isAccessibilityTrusted
    }

    /// 창 추적과 데스크톱 필터를 한 번 연결하고 미확정 상태가 있을 때만 보조 타이머 시작.
    func start(settingsStore: AppSettingsStore) {
        guard snapshotSubscription == nil else { return }
        startedAt = Date()
        hasRequiredPermissions = isAccessibilityTrusted()
        tracker.start()

        snapshotSubscription = tracker.$snapshot
            .handleEvents(receiveOutput: { [weak self] in self?.suspendedDesktopMoves.reconcile(with: $0) })
            .receive(on: DispatchQueue.main)
            .sink { [weak self] newSnapshot in
                self?.handleSnapshotUpdate(newSnapshot)
            }

        observeDesktopScope(settingsStore)

        // 피드백과 예측 상태가 있을 때만 타이머를 시작.
        updateFeedbackTimer()
    }

    /// 중지 이후 도착한 실행 결과가 타이머를 다시 시작하지 않도록 구독 상태를 확인.
    private var isRunning: Bool { snapshotSubscription != nil }

    /// 추적·구독·보류 동작·앱 실행 세션을 해제해 정지 뒤 예약 실행 방지.
    func stop() {
        intentPipeline.cancelPendingPlan()
        displayMoves.cancelAll()
        tracker.stop()
        snapshotSubscription?.cancel()
        snapshotSubscription = nil
        desktopFilterSubscription = nil
        suspendedDesktopMoves = SuspendedWindowDesktopMoves()
        if !hiddenDesktopWindowIDs.isEmpty { hiddenDesktopWindowIDs = [] }
        feedbackTimer?.invalidate()
        feedbackTimer = nil
        titleSettleTimer?.invalidate()
        titleSettleTimer = nil
        for held in heldActionsByWindowID.values { held.workItem.cancel() }
        heldActionsByWindowID.removeAll()
        recentMinimizeDispatchAtByWindowID.removeAll()
        intentPipeline.resetFeedback()
        publishFeedbackEntries()
        if !optimisticStatesByWindowID.isEmpty { optimisticStatesByWindowID = [:] }
        appLauncher.stopLaunchSessions()
    }

    /// 창·Space·화면·설정 변경을 합쳐 현재 데스크톱 필터를 별도 직렬 큐에서 계산.
    private func observeDesktopScope(_ settingsStore: AppSettingsStore) {
        let changes = Publishers.Merge(
            NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.activeSpaceDidChangeNotification),
            NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)
        ).map { _ in () }
            .merge(with: tracker.trackedWindowVisibilityDidChange)
            .receive(on: DispatchQueue.main)
            .prepend(())

        desktopFilterSubscription = $snapshot.combineLatest(
            changes,
            settingsStore.$taskbarDesktopScope.removeDuplicates()
        )
        .compactMap { [weak self] snapshot, _, scope -> DesktopFilterInput? in
            guard let self else { return nil }
            return (
                snapshot, self.displayTableProvider().connectedUUIDs, NSScreen.screensHaveSeparateSpaces,
                self.suspendedDesktopMoves, scope
            )
        }
        .receive(on: desktopSpaceQueue)
        .map(Self.makeDesktopWindowFilter())
        .removeDuplicates()
        .receive(on: DispatchQueue.main)
        .sink { [weak self] hidden in
            guard let self, self.hiddenDesktopWindowIDs != hidden else { return }
            self.hiddenDesktopWindowIDs = hidden
        }
    }

    private typealias DesktopFilterInput = (
        DockSnapshot, Set<String>, Bool, SuspendedWindowDesktopMoves, TaskbarDesktopScope
    )

    /// 직렬 큐의 필터 상태를 유지해 숨긴 창을 다른 화면으로 옮긴 기록 보존.
    private nonisolated static func makeDesktopWindowFilter() -> (DesktopFilterInput) -> Set<String> {
        var filter = TaskbarDesktopFilter()
        return { input in
            let (snapshot, connected, separate, moves, scope) = input
            let items = StripItem.items(from: snapshot)
            // 전체 데스크톱 표시 중에도 숨긴 창의 Space 기록은 후속 전환을 위해 유지.
            guard scope == .currentDesktop else {
                filter.retainSuspendedMembership(items: items)
                return []
            }
            let currentSpaces = ManagedSpaceLayoutReader.currentSpaceIDsByDisplay(
                connectedUUIDs: connected,
                separateSpaces: separate
            )
            return filter.hiddenWindowIDs(
                items: items,
                currentSpaceByDisplay: currentSpaces,
                moves: moves
            ) {
                WindowSpaceMembershipReader.spaceIDs(forWindowNumber: Int($0))
            }
        }
    }

    deinit {
        feedbackTimer?.invalidate()
        titleSettleTimer?.invalidate()
        snapshotSubscription?.cancel()
        for held in heldActionsByWindowID.values { held.workItem.cancel() }
    }

    /// 현재 메모리 스냅샷을 내보내고 파일 저장 실패는 진단 로그로 기록.
    func exportDebugSnapshot() {
        do {
            let url = try TaskbarDebugSnapshotExporter.export(snapshot: snapshot)
            debugSnapshotLogger.info("exported debug snapshot path=\(url.path, privacy: .public)")
        } catch {
            debugSnapshotLogger.error("export failed error=\(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - 창 조작과 화면 간 이동

    func toggle(windowID: String) { trigger(.toggle(WindowID(rawValue: windowID))) }
    func activate(windowID: String) { trigger(.activate(WindowID(rawValue: windowID))) }
    func minimize(windowID: String) { trigger(.minimize(WindowID(rawValue: windowID))) }
    func hide(windowID: String) { trigger(.hide(WindowID(rawValue: windowID))) }
    func close(windowID: String) { trigger(.close(WindowID(rawValue: windowID))) }
    func quit(windowID: String) { trigger(.quit(WindowID(rawValue: windowID))) }
    func newWindow(windowID: String) { trigger(.newWindow(WindowID(rawValue: windowID))) }

    /// 표시 당시 슬롯과 현재 앱 또는 대표 창이 일치하는 미리보기 대상만 유지.
    func isPreviewTargetCurrent(_ target: WindowPreviewTarget) -> Bool {
        guard isRunning, isAccessibilityTrusted(), !hiddenDesktopWindowIDs.contains(target.slotID),
            let record = tracker.snapshot.windows[WindowID(rawValue: target.actionWindowID)],
            record.status != .closedPending, record.status != .disappeared
        else { return false }
        return target.isCurrent(in: tracker.snapshot)
    }

    /// 미리보기의 실제 창과 창 없는 앱 카드를 구분해 표시했던 대상에만 동작을 전달.
    @discardableResult
    func performPreviewAction(_ action: WindowPreviewAction, target: WindowPreviewTarget) async -> Bool {
        guard isPreviewTargetCurrent(target), let processStart = ProcessLiveness.startTime(pid: target.pid) else {
            return false
        }
        let id = WindowID(rawValue: target.actionWindowID)
        let intent: UserIntent
        let kind: PlatformActionRequest.ActionKind
        switch (action, target.closeAction) {
        case (.activate, _): (intent, kind) = (.activate(id), .activateWindow)
        case (.close, .quitApp): (intent, kind) = (.quit(id), .quitApp)
        case (.close, .closeWindow): (intent, kind) = (.close(id), .closeWindow)
        case (.close, nil): return false
        }
        guard acceptIntent(intent) else { return false }
        intentPipeline.cancelPendingPlan()
        let request = PlatformActionRequest(kind: kind, windowID: id)
        let knownMinimized =
            tracker.snapshot.windows[id]?.status == .minimized
            || MinimizeSettleGate.dispatchPrior(
                minimizeDispatchedAt: recentMinimizeDispatchAtByWindowID[target.actionWindowID],
                now: Date()
            )
        let requestID = intentPipeline.registerPending(intent: intent, request: request)
        publishFeedbackEntries()
        updateFeedbackTimer()

        let executor = actionExecutor
        let isCurrent: @Sendable () -> Bool = { [weak self] in
            guard let self else { return false }
            return DispatchQueue.main.sync {
                MainActor.assumeIsolated {
                    self.intentPipeline.feedbackState.isExecuting(requestID) && self.isPreviewTargetCurrent(target)
                }
            }
        }
        let success = await withCheckedContinuation { continuation in
            Self.actionQueue.async {
                if let cgWindowID = target.cgWindowID {
                    continuation.resume(
                        returning: executor.executePreviewAction(
                            action,
                            pid: target.pid,
                            cgWindowID: cgWindowID,
                            processStart: processStart,
                            knownMinimized: knownMinimized,
                            isCurrent: isCurrent
                        )
                    )
                } else if kind == .quitApp {
                    continuation.resume(
                        returning: executor.quitWindowlessPreviewApp(
                            pid: target.pid,
                            actionID: target.actionWindowID,
                            processStart: processStart,
                            isCurrent: isCurrent
                        )
                    )
                } else {
                    continuation.resume(
                        returning: executor.activateWindowlessPreviewApp(
                            pid: target.pid,
                            actionID: target.actionWindowID,
                            processStart: processStart,
                            isCurrent: isCurrent
                        )
                    )
                }
            }
        }
        intentPipeline.registerExecutionResult(requestID, success: success)
        publishFeedbackEntries()
        updateFeedbackTimer()
        return success
    }

    /// 창이 있는 작업은 창을 옮기고, 창 없는 앱은 현재 세션의 표시 화면을 변경.
    func handleCrossStripDrop(payload: DragPayload, toDisplayUUID uuid: String) {
        if let item = payload.item, !item.isAppLevelFallback {
            if Self.displayTraceEnabled {
                displayTraceLogger.info(
                    "drop window id=\(item.id, privacy: .public) pid=\(item.pid) cg=\(item.cgWindowID ?? 0) from=\(item.displayUUID ?? "nil", privacy: .public) to=\(uuid, privacy: .public)"
                )
            }
            moveWindow(item: item, toDisplayUUID: uuid)
        } else {
            if Self.displayTraceEnabled {
                displayTraceLogger.info(
                    "drop no-window bundle=\(payload.bundleID, privacy: .public) id=\(payload.id, privacy: .public) to=\(uuid, privacy: .public)"
                )
            }
            guard !payload.bundleID.isEmpty else { return }
            noWindowHomeByBundle[payload.bundleID] = uuid
            tracker.noteNoWindowHome(bundleID: payload.bundleID, displayUUID: uuid)
        }
    }

    /// 사용자가 시작한 화면 이동을 우선하고, 복원 직후 화면 밖에 남은 창만 한 번 보정.
    private func recoverRestoredWindow(pid: pid_t, windowID: CGWindowID) {
        guard isRunning, isAccessibilityTrusted(), !displayMoves.hasPendingMove(windowID: windowID) else { return }
        displayMoves.submit(windowID: windowID) {
            await PlatformActionExecutor.recoverRestoredWindow(pid: pid, windowID: windowID) {
                DisplayIdentity.topologySnapshot()
            }
        } apply: { [weak self] result in
            if Self.displayTraceEnabled, case let .failure(reason, _) = result {
                self?.displayTraceLogger.notice(
                    "restore position failed pid=\(pid) cg=\(windowID) reason=\(String(describing: reason))"
                )
            }
        }
    }

    /// 포커스를 유지하면서 창을 대상 화면으로 이동. 탭 그룹은 대표 창만 이동.
    /// 화면 귀속을 먼저 갱신한 뒤 AX 위치를 쓰고 실제 이동 여부를 확인.
    func moveWindow(item: StripItem, toDisplayUUID uuid: String) {
        guard !item.isAppLevelFallback else { return }
        // 드래그 도중 탭이 바뀔 수 있으므로 현재 스냅샷의 작업 ID로 창 번호를 다시 조회.
        let representative = StripItem.items(from: tracker.snapshot).first { $0.id == item.id } ?? item
        guard let cgWindowID = representative.cgWindowID, cgWindowID != 0 else { return }
        let table = displayTableProvider()
        guard let target = table.displays.first(where: { $0.uuid == uuid }) else { return }
        let pid = pid_t(representative.pid)
        let previous = representative.displayUUID ?? item.displayUUID
        let noted = tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindowID, displayUUID: uuid)
        if Self.displayTraceEnabled {
            displayTraceLogger.info(
                "moveWindow optimistic noted=\(noted) pid=\(pid) cg=\(cgWindowID) to=\(uuid, privacy: .public)"
            )
        }
        guard noted else { return }
        if previous != uuid, representative.isMinimizedOrHidden {
            let spaces = ManagedSpaceLayoutReader.currentSpaceIDsByDisplay(
                connectedUUIDs: table.connectedUUIDs,
                separateSpaces: NSScreen.screensHaveSeparateSpaces
            )
            suspendedDesktopMoves.record(groupID: item.id, displayUUID: uuid, spaceID: spaces[uuid])
        }
        let trace = Self.displayTraceEnabled ? displayTraceLogger : nil
        displayMoves.submit(windowID: cgWindowID) { () -> WindowDisplayMove.Result in
            let reader = AXWindowReader()
            // AX에서 사라진 창은 다시 나타날 때까지 지정한 화면에 표시.
            guard let handle = reader.captureHandle(forPID: pid, cgWindowID: cgWindowID, messagingTimeout: 0.1),
                let current = reader.frame(of: handle.element, messagingTimeout: 0.1)
            else {
                trace?.info("moveWindow no AX handle pid=\(pid) cg=\(cgWindowID) → pin untilVisible")
                return .unavailable
            }
            return WindowDisplayMove.perform(
                window: current,
                previousDisplayUUID: previous,
                target: target,
                table: table,
                readFrame: { reader.frame(of: handle.element, messagingTimeout: 0.1) }
            ) { frame in
                let result = reader.setFrame(
                    frame,
                    for: handle.element,
                    messagingTimeout: 0.1,
                    verificationTolerance: 8
                )
                if case let .success(actual) = result { return actual }
                trace?.info(
                    "moveWindow setFrame failed pid=\(pid) cg=\(cgWindowID) result=\(String(describing: result), privacy: .public)"
                )
                return nil
            }
        } apply: { [weak self] result in
            guard let self else { return }
            switch result {
            case .cancelled:
                return
            case .unavailable:
                tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindowID, displayUUID: uuid, hold: .untilVisible)
            case .landed(let frame):
                trace?.info(
                    "moveWindow landed pid=\(pid) cg=\(cgWindowID) frame=\(String(describing: frame), privacy: .public)"
                )
                tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindowID, displayUUID: uuid, hold: .brief)
            case .failed(let previous):
                let verdict = tracker.resolveFailedWindowMove(
                    pid: pid,
                    cgWindowID: cgWindowID,
                    target: uuid,
                    previous: previous
                )
                trace?.info("moveWindow failed → \(String(describing: verdict), privacy: .public)")
            }
        }
    }

    // MARK: - 사용자 입력에 따른 창 동작 계획과 실행

    /// 이전 보류 동작을 정리한 뒤 계획·예측·피드백을 먼저 반영하고 실제 동작 실행.
    private func trigger(_ intent: UserIntent) {
        // 사용자 입력 이후의 메인 스레드 지연을 구분하기 위한 추적 시작 시점.
        HoverTrace.action("\(intent.action)", phase: "begin")
        defer { HoverTrace.action("\(intent.action)", phase: "dispatched") }
        guard acceptIntent(intent) else { return }
        intentPipeline.plan(
            intent,
            state: { (self.snapshot, self.optimisticStatesByWindowID) },
            perform: { self.executePlannedIntent(intent, request: $0) }
        )
    }

    private func executePlannedIntent(_ intent: UserIntent, request: PlatformActionRequest) {
        // AX 조회 없이 계획 수립에 실제 사용한 활성 상태를 기록.
        if Self.chipProbeEnabled,
            case .toggle(let wid) = intent,
            let record = snapshot.windows[wid]
        {
            let runningApp = NSRunningApplication(processIdentifier: record.pid)
            let freshActive = runningApp?.isActive == true
            let optimisticStatus = optimisticStatesByWindowID[wid.rawValue]?.status.rawValue ?? "none"
            chipProbeLogger.info(
                "toggle-planned windowID=\(wid.rawValue, privacy: .public) app=\(runningApp?.localizedName ?? "(unknown)", privacy: .public) bundleID=\(record.bundleIdentifier ?? "(none)", privacy: .public) recordStatus=\(record.status.rawValue, privacy: .public) optimisticStatus=\(optimisticStatus, privacy: .public) freshActive=\(freshActive, privacy: .public) plannedAction=\(request.kind.rawValue, privacy: .public)"
            )
        }

        if ClickLatencyTrace.isEnabled, let wid = request.windowID?.rawValue {
            let record = snapshot.windows[WindowID(rawValue: wid)]
            ClickLatencyTrace.begin(
                windowID: wid,
                kind: request.kind.rawValue,
                status: record?.status.rawValue ?? "unknown",
                bundleID: record?.bundleIdentifier
            )
        }

        // 복원 여부는 계획에 사용한 상태를 기준으로 판정. 예측 상태가 우선.
        let effectiveStatusAtPlan: WindowStatus? = request.windowID.flatMap { wid in
            optimisticStatesByWindowID[wid.rawValue]?.status ?? snapshot.windows[wid]?.status
        }
        applyOptimisticState(for: request, wasMinimizedAtPlan: effectiveStatusAtPlan == .minimized)
        let requestID = intentPipeline.registerPending(intent: intent, request: request)
        publishFeedbackEntries()
        updateFeedbackTimer()

        routeThroughSettleGate(request: request, requestID: requestID)
    }

    /// 사용자 입력의 동기식 AX 호출을 처리하는 별도 동시 큐. 입력이 백그라운드 창 조사 뒤에서 대기하는 일을 방지.
    static let actionQueue = DispatchQueue(
        label: "\(TaskbarIdentity.bundleID).window-action",
        qos: .userInitiated,
        attributes: .concurrent
    )

    // MARK: - 최소화 전환 중 후속 동작 보류와 재개

    /// 같은 창을 최소화한 직후에는 스냅샷 확인 또는 1초 제한까지 재활성화를 보류.
    /// 최근 2초 안에 최소화를 요청한 경우 복원 순서를 유지해 다른 창이 전면에 나오는 일을 방지.
    private struct HeldAction {
        let request: PlatformActionRequest
        /// 같은 창에서 다음 입력을 받으면 대기 요청을 취소하므로 기준 최소화 시각은 고정.
        let anchor: Date
        let requestID: IntentFeedbackState.RequestID
        var workItem: DispatchWorkItem
    }

    private var recentMinimizeDispatchAtByWindowID: [String: Date] = [:]
    private var heldActionsByWindowID: [String: HeldAction] = [:]

    /// 최소화 직후의 활성화만 확인 또는 제한 시간까지 보류하고 다른 요청은 즉시 전달.
    private func routeThroughSettleGate(request: PlatformActionRequest, requestID: IntentFeedbackState.RequestID) {
        guard Self.settleGateEnabled, let windowID = request.windowID?.rawValue else {
            dispatchToExecutor(request, requestID: requestID)
            return
        }
        if request.kind == .minimizeWindow {
            // 최소화 애니메이션 중에는 AX 재조회가 실제 성공을 실패로 보고할 수 있으므로 기준 시각은 시간 만료로만 해제.
            if !windowID.hasPrefix("app-") {
                recentMinimizeDispatchAtByWindowID[windowID] = Date()
            }
            dispatchToExecutor(request, requestID: requestID)
            return
        }
        let verdict = MinimizeSettleGate.verdict(
            requestKind: request.kind,
            minimizeDispatchedAt: recentMinimizeDispatchAtByWindowID[windowID],
            snapshotConfirmsMinimized: snapshot.windows[WindowID(rawValue: windowID)]?.status == .minimized,
            now: Date()
        )
        switch verdict {
        case .dispatchNow:
            dispatchToExecutor(request, requestID: requestID)
        case .hold(let until):
            ClickLatencyTrace.mark(windowID: windowID, "settleGate", detail: "hold")
            holdAction(request, requestID: requestID, until: until)
        }
    }

    /// 최소화 기준 시각과 새 세대를 묶어 같은 창의 오래된 예약 실행 차단.
    private func holdAction(_ request: PlatformActionRequest, requestID: IntentFeedbackState.RequestID, until: Date) {
        let windowID = requestID.windowID
        guard let anchor = recentMinimizeDispatchAtByWindowID[windowID] else {
            // 판정 이후 기준 시각이 사라졌으면 즉시 실행.
            dispatchToExecutor(request, requestID: requestID)
            return
        }
        let workItem = makeFlushWorkItem(requestID)
        heldActionsByWindowID[windowID] = HeldAction(
            request: request,
            anchor: anchor,
            requestID: requestID,
            workItem: workItem
        )
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow), execute: workItem)
    }

    /// 예약된 실행을 메인 액터로 전달하고 최종 세대 확인은 실제 실행 직전에 수행.
    private func makeFlushWorkItem(_ requestID: IntentFeedbackState.RequestID) -> DispatchWorkItem {
        DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.flushHeldAction(requestID)
            }
        }
    }

    /// 현재 런타임의 같은 세대 요청만 재평가하여 실행하거나 최종 기한에 다시 예약.
    private func flushHeldAction(_ requestID: IntentFeedbackState.RequestID) {
        let windowID = requestID.windowID
        guard isRunning,
            let held = heldActionsByWindowID[windowID],
            held.requestID == requestID
        else { return }
        let verdict = MinimizeSettleGate.verdict(
            requestKind: held.request.kind,
            minimizeDispatchedAt: held.anchor,
            snapshotConfirmsMinimized: snapshot.windows[WindowID(rawValue: windowID)]?.status == .minimized,
            now: Date()
        )
        switch verdict {
        case .dispatchNow:
            heldActionsByWindowID.removeValue(forKey: windowID)
            let confirmed = snapshot.windows[WindowID(rawValue: windowID)]?.status == .minimized
            ClickLatencyTrace.mark(windowID: windowID, "settleGateFlush", detail: confirmed ? "confirmed" : "cap")
            dispatchToExecutor(held.request, requestID: requestID)
        case .hold(let until):
            // 대기 시간이 지났어도 스냅샷이 확인되지 않았으면 최종 기한에 다시 검사.
            held.workItem.cancel()
            let workItem = makeFlushWorkItem(requestID)
            heldActionsByWindowID[windowID]?.workItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + max(0, until.timeIntervalSinceNow), execute: workItem)
        }
    }

    /// 스냅샷이나 피드백 갱신 때 대기 요청을 재평가해 확인된 활성화를 즉시 실행.
    private func reevaluateHeldActions(now: Date = Date()) {
        if !recentMinimizeDispatchAtByWindowID.isEmpty {
            // 복원 순서 판정에 쓰이는 2초 동안 기준 시각을 유지.
            recentMinimizeDispatchAtByWindowID = recentMinimizeDispatchAtByWindowID.filter {
                now.timeIntervalSince($0.value) < MinimizeSettleGate.priorWindow
            }
        }
        guard !heldActionsByWindowID.isEmpty else { return }
        for (windowID, held) in heldActionsByWindowID {
            let verdict = MinimizeSettleGate.verdict(
                requestKind: held.request.kind,
                minimizeDispatchedAt: held.anchor,
                snapshotConfirmsMinimized: snapshot.windows[WindowID(rawValue: windowID)]?.status == .minimized,
                now: now
            )
            guard case .dispatchNow = verdict else { continue }
            held.workItem.cancel()
            heldActionsByWindowID.removeValue(forKey: windowID)
            let confirmed = snapshot.windows[WindowID(rawValue: windowID)]?.status == .minimized
            ClickLatencyTrace.mark(windowID: windowID, "settleGateFlush", detail: confirmed ? "confirmed" : "cap")
            dispatchToExecutor(held.request, requestID: held.requestID)
        }
    }

    /// 보류 중인 복원은 새 입력으로 대체할 수 있다. 중복 확인 전에 보류 요청을 해제한다.
    private func acceptIntent(_ intent: UserIntent) -> Bool {
        if let held = heldActionsByWindowID.removeValue(forKey: intent.windowID.rawValue) {
            held.workItem.cancel()
            intentPipeline.registerExecutionResult(held.requestID, success: false)
        }
        return intentPipeline.accept(intent, launchingBundleIDs: launchingBundleIDs)
    }

    /// 실행할 시점에 스냅샷을 다시 읽어 대기 중 확인된 최소화 상태를 복원에 반영.
    private func dispatchToExecutor(_ request: PlatformActionRequest, requestID: IntentFeedbackState.RequestID) {
        let executor = actionExecutor
        let capturedSnapshot = snapshot
        // 모든 실행 경로가 메인 스레드에서 같은 기준으로 최근 최소화 여부를 판정.
        let forcedMinimizedPrior =
            request.kind == .activateWindow
            && MinimizeSettleGate.dispatchPrior(
                minimizeDispatchedAt: request.windowID.flatMap { recentMinimizeDispatchAtByWindowID[$0.rawValue] },
                now: Date()
            )
        // 창이 최소화되기 전에 다음 활성 창을 예측해야 연속 클릭을 올바르게 처리할 수 있음.
        // 사용자가 직접 만든 예측이 우선하며 다음 스냅샷에서 실제 활성 창을 확인.
        let onHandoffActivePrediction: ((WindowID) -> Void)? =
            ((request.kind == .minimizeWindow || request.kind == .closeWindow) && Self.handoffActivePredictionEnabled)
            ? { [weak self] windowID in
                Task { @MainActor [weak self] in
                    guard let self, self.intentPipeline.feedbackState.isExecuting(requestID) else { return }
                    guard self.optimisticStatesByWindowID[windowID.rawValue] == nil else { return }
                    // 실행 요청 뒤 상태가 바뀔 수 있으므로 현재도 표시 가능한 창만 다음 활성 창으로 예측.
                    guard let current = self.snapshot.windows[windowID],
                        current.status != .minimized, current.status != .hidden
                    else { return }
                    self.optimisticStatesByWindowID[windowID.rawValue] = OptimisticWindowState(
                        status: .active,
                        createdAt: Date(),
                        focusHandoffGrace: true,
                        systemPredicted: true
                    )
                }
            }
            : nil
        // 실행 큐에서 한 번 호출하는 콜백. 상태 변경은 메인 액터에 전달.
        nonisolated(unsafe) let handoffPrediction = onHandoffActivePrediction
        Self.actionQueue.async { [weak self] in
            // 실행 결과에서 알 수 없는 큐 대기 시간을 별도로 측정.
            ClickLatencyTrace.mark(windowID: request.windowID?.rawValue, "execStart")
            let success = executor.execute(
                request,
                snapshot: capturedSnapshot,
                forcedMinimizedPrior: forcedMinimizedPrior,
                onHandoffActivePrediction: handoffPrediction
            )
            ClickLatencyTrace.end(windowID: request.windowID?.rawValue, success: success)
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.intentPipeline.registerExecutionResult(requestID, success: success)
                self.publishFeedbackEntries()
                // 런타임 중지 후 도착한 콜백은 타이머를 재시작할 수 없음.
                self.updateFeedbackTimer()
            }
        }
    }

    /// 선택한 설치 경로의 실행 중인 앱을 표시하거나 해당 경로로 실행 요청.
    @discardableResult
    func openApplication(_ bundleID: String, preferredURL: URL? = nil, toggleFrontWindow: Bool = false) -> Bool {
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            $0.activationPolicy == .regular && !$0.isTerminated && ProcessLiveness.isAlive(pid: $0.processIdentifier)
        }
        let candidates =
            preferredURL.map { url in
                running.filter {
                    $0.bundleURL.map(AppLaunchTargetDecision.canonicalPath)
                        == AppLaunchTargetDecision.canonicalPath(url)
                }
            } ?? running
        guard let app = candidates.first(where: \.isActive) ?? candidates.first else {
            intentPipeline.cancelPendingPlan()
            return appLauncher.beginLaunch(bundleID, preferredURL: preferredURL)
        }
        let id = WindowListMenuPlan.preferredWindow(snapshot: snapshot, bundleID: bundleID, pid: app.processIdentifier)
        // 실행 중인 프로세스가 먼저 보이더라도 첫 창을 기다리는 동안에는 다시 열기를 요청하지 않는다.
        guard id != nil || !launchingBundleIDs.contains(bundleID) else { return false }
        // 앱이 숨겨지면 스냅샷의 모든 창 상태가 hidden이므로 실제 최소화 여부는 AX에서 확인.
        if !app.isHidden, let id {
            if toggleFrontWindow {
                toggle(windowID: id)
            } else {
                activate(windowID: id)
            }
        } else {
            let executor = actionExecutor
            intentPipeline.cancelPendingPlan()
            Self.actionQueue.async { executor.showRunningApplication(app) }
        }
        return true
    }

    /// 최신 관측값을 기준으로 실행 대기·제목 안정화·피드백·예측·보류 동작을 함께 조정.
    private func handleSnapshotUpdate(_ newSnapshot: DockSnapshot) {
        if snapshot != newSnapshot { snapshot = newSnapshot }
        // 실제 창이 생기면 창 없는 앱에 지정한 화면을 해제.
        if !noWindowHomeByBundle.isEmpty {
            for record in newSnapshot.windows.values where record.cgWindowID != nil {
                if let bid = record.bundleIdentifier, noWindowHomeByBundle[bid] != nil {
                    noWindowHomeByBundle.removeValue(forKey: bid)
                }
            }
        }
        appLauncher.reconcileLaunchingStates(with: newSnapshot)
        reconcileTitleSettle(with: newSnapshot)
        let trusted = isAccessibilityTrusted()
        if hasRequiredPermissions != trusted { hasRequiredPermissions = trusted }
        intentPipeline.reconcile(with: newSnapshot)
        publishFeedbackEntries()
        reconcileOptimisticStates()
        reevaluateHeldActions()
        updateFeedbackTimer()
        if let startedAt {
            let ms = Int(Date().timeIntervalSince(startedAt) * 1000)
            debugState.setObservationStatusText(
                hasRequiredPermissions
                    ? String(format: String(localized: "Tracking started in %d ms"), ms)
                    : String(localized: "Window list only")
            )
            self.startedAt = nil
        }
    }

    /// 동결한 제목 중 가장 이른 해제 시점에 스냅샷을 다시 확인. 표시 제목이 바뀔 때만 발행.
    private func reconcileTitleSettle(with newSnapshot: DockSnapshot) {
        guard titleSettleEnabled else { return }
        var rawTitles: [String: String] = [:]
        for item in StripItem.items(from: newSnapshot) where !item.isAppLevelFallback {
            rawTitles[item.id] = item.title
        }
        let now = ProcessInfo.processInfo.systemUptime
        let held = titleSettle.observe(rawTitles: rawTitles, now: now)
        if held != heldLabelTitlesByChipID { heldLabelTitlesByChipID = held }

        titleSettleTimer?.invalidate()
        titleSettleTimer = nil
        guard let releaseAt = titleSettle.nextReleaseAt else { return }
        let delay = max(0.05, releaseAt - now + 0.05)
        titleSettleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning else { return }
                self.reconcileTitleSettle(with: self.snapshot)
            }
        }
    }

    /// 새 스냅샷이 없어도 시간 경과에 따른 피드백·예측 만료와 보류 실행 재평가.
    private func tickFeedback() {
        intentPipeline.reconcile(with: snapshot)
        publishFeedbackEntries()
        reconcileOptimisticStates()
        reevaluateHeldActions()
        updateFeedbackTimer()
    }

    /// 피드백 변경은 별도 디버그 상태에 반영해 작업표시줄의 불필요한 갱신을 방지.
    private func publishFeedbackEntries() {
        let next = intentPipeline.feedbackState.entriesByWindowID
        debugState.setFeedbackEntries(next)
    }

    /// 만료할 피드백이나 예측이 있을 때만 주기적으로 스냅샷과 대조.
    private func updateFeedbackTimer() {
        let shouldTick = FeedbackTickPolicy.shouldTick(
            isRunning: isRunning,
            hasFeedbackEntries: !intentPipeline.feedbackState.entriesByWindowID.isEmpty,
            hasOptimisticStates: !optimisticStatesByWindowID.isEmpty
        )
        guard shouldTick else {
            feedbackTimer?.invalidate()
            feedbackTimer = nil
            return
        }
        guard feedbackTimer == nil else { return }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.tickFeedback() }
        }
        timer.tolerance = 0.05
        feedbackTimer = timer
    }

    // MARK: - 창 상태 예측과 실제 관측값 대조

    /// 피드백 대기 제한 시간과 예측 상태 만료 시간을 일치시킴.
    private static let optimisticTimeout: TimeInterval = 4.0

    /// 앱 숨김 예측은 클릭한 작업에만 적용. 같은 앱의 다른 창은 실제 스냅샷을 따름.
    private func applyOptimisticState(for request: PlatformActionRequest, wasMinimizedAtPlan: Bool) {
        let state: OptimisticWindowState?
        switch request.kind {
        case .activateWindow:
            state = OptimisticWindowState(status: .active, createdAt: Date(), focusHandoffGrace: wasMinimizedAtPlan)
        case .minimizeWindow:
            state = OptimisticWindowState(status: .minimized, createdAt: Date())
        case .hideApp:
            state = OptimisticWindowState(status: .hidden, createdAt: Date())
        case .closeWindow, .quitApp, .newWindow:
            state = nil
        }
        guard let state, let windowID = request.windowID else { return }
        optimisticStatesByWindowID[windowID.rawValue] = state
    }

    /// 스냅샷이 예측을 확인하거나 창이 사라지면 예측을 해제. 기한 안에 확인되지 않으면 관측 상태로 복귀.
    private func reconcileOptimisticStates(now: Date = Date()) {
        guard !optimisticStatesByWindowID.isEmpty else { return }
        let next = optimisticStatesByWindowID.filter { windowID, state in
            let cleared: String?
            if now.timeIntervalSince(state.createdAt) > Self.optimisticTimeout {
                cleared = "timeout"
            } else if snapshot.windows[WindowID(rawValue: windowID)] == nil {
                cleared = "window-gone"
            } else if let record = snapshot.windows[WindowID(rawValue: windowID)],
                Self.optimisticConfirmed(predicted: state.status, actual: record.status)
            {
                cleared = "confirmed"
            } else if let record = snapshot.windows[WindowID(rawValue: windowID)],
                OptimisticWindowState.systemPredictionFalsified(state: state, actual: record.status)
            {
                cleared = "prediction-falsified"
            } else if OptimisticWindowState.supersededByActiveSibling(
                windowID: windowID,
                state: state,
                now: now,
                optimisticStates: optimisticStatesByWindowID,
                snapshot: snapshot,
                handoffGraceEnabled: Self.handoffActiveGraceEnabled
            ) {
                cleared = "superseded-by-active-sibling"
            } else {
                cleared = nil
            }
            if Self.chipProbeEnabled, let cleared {
                chipProbeLogger.info(
                    "optimistic-cleared windowID=\(windowID, privacy: .public) predicted=\(state.status.rawValue, privacy: .public) ageMs=\(Int(now.timeIntervalSince(state.createdAt) * 1000), privacy: .public) reason=\(cleared, privacy: .public)"
                )
            }
            return cleared == nil
        }
        if next != optimisticStatesByWindowID {
            optimisticStatesByWindowID = next
        }
    }

    /// 최소화와 숨김은 스냅샷에서 잠시 사라진 상태로 관측될 수 있음.
    private static func optimisticConfirmed(predicted: WindowStatus, actual: WindowStatus) -> Bool {
        if predicted == actual { return true }
        if (predicted == .minimized || predicted == .hidden) && actual == .disappeared { return true }
        return false
    }
}
