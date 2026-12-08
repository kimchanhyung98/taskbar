import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import os

struct DiagnosticAdmissionRecord: Equatable {
    let verdict: String
    let source: String
    let at: Date
}

protocol AppTrackerProcessProviding: Sendable {
    func isAlive(pid: pid_t) -> Bool
    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity
    /// .regular 활성화 정책 여부. LaunchServices가 PID를 확인하지 못하면 nil. 생존 여부와 별개.
    func isRegularApplication(pid: pid_t) -> Bool?
}

extension AppTrackerProcessProviding {
    /// 정책을 확인할 수 없는 프로세스는 NonRegularEvictionDecision에서 유지.
    func isRegularApplication(pid: pid_t) -> Bool? { nil }
}

struct LiveAppTrackerProcessProvider: AppTrackerProcessProviding {
    func isAlive(pid: pid_t) -> Bool {
        ProcessLiveness.isAlive(pid: pid)
    }

    func isRegularApplication(pid: pid_t) -> Bool? {
        // 마지막 좌석 해제 후 또는 60초 전체 검사에서만 LaunchServices로 정책 조회.
        NSRunningApplication(processIdentifier: pid).map { $0.activationPolicy == .regular }
    }

    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity {
        let start = ProcessLiveness.startTime(pid: pid)
        return ScanAdmissionDecision.ProcessIdentity(
            pid: pid,
            startTimeSec: start.map { Int64($0.tv_sec) },
            startTimeUsec: start.map { $0.tv_usec },
            bundleID: bundleID
        )
    }
}

@MainActor
final class AppTracker: ObservableObject {
    @Published private(set) var snapshot: DockSnapshot = .empty
    let trackedWindowVisibilityDidChange = PassthroughSubject<Void, Never>()

    private var apps: [pid_t: AppEntry] = [:]
    private(set) var lastAdmissionVerdictByPID: [pid_t: DiagnosticAdmissionRecord] = [:]

    /// 현재 표시 순서를 보존한 진단용 앱 목록 반환.
    func diagnosticApps() -> [AppEntry] {
        appOrder.compactMap { apps[$0] }
    }

    /// 로그 활성화와 무관하게 마지막 등록 판정과 출처 보관.
    func noteAdmissionVerdict(pid: pid_t, verdict: String, source: String) {
        lastAdmissionVerdictByPID[pid] = DiagnosticAdmissionRecord(verdict: verdict, source: source, at: Date())
    }
    private var appOrder: [pid_t] = []
    private var observers: [pid_t: AppWindowObserver] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var reconcileTimer: Timer?
    private var frontmostPollTimer: Timer?
    private var isScanningCandidates = false
    /// 정지 이전에 예약한 조회와 콜백의 상태 반영 차단.
    private var lifecycleGeneration: UInt64 = 0
    /// 마지막 좌석 해제 후 .regular 정책 유지 여부를 재확인하는 PID별 작업.
    /// 창 닫힘 알림보다 늦게 .accessory로 전환되는 앱에도 대응.
    private var nonRegularEvictionTasks: [pid_t: Task<Void, Never>] = [:]
    private static let nonRegularEvictionDelays: [TimeInterval] = [0.2, 0.5, 1.0, 2.0, 5.0]
    /// 동작 실행용 AX 요소 캐시. 창 조회에서 채우고 PlatformActionExecutor에서 사용.
    /// DockSnapshot에는 AX 핸들을 포함하지 않음.
    private let elementCache = AXElementCache.shared
    private var destroyedCGIDs: [CGWindowID: Date] = [:]
    private static let tombstoneTTL: TimeInterval = 3.0
    /// 최소화 좌석의 유령 여부를 확인하기 전 필요한 연속 AX 누락 시간.
    /// 이후 가시 이력·CG 존재·AX 조회 성공·AX 형제 좌석 존재 조건도 확인.
    private static let phantomReapGrace: TimeInterval = 10.0
    /// 현재 메인 스레드 처리 중 모은 구독 재시도 후보. 회차당 최대 하나 실행.
    private var retryCandidates: [WindowSubscriptionRetryCandidate<AXElementKey>] = []
    private var retryFlushScheduled = false
    private var nextRetryFlushID: UInt64 = 0

    /// 직전 스냅샷의 CG 화면 표시 ID. AX 알림이 없는 탭 전환도 집합 변화로 감지.
    private var lastOnScreenCGIDs: Set<CGWindowID> = []

    /// 좌석 token에 사용하는 전역 증가 번호. 재사용 가능한 cgID에서 파생하지 않음.
    private var nextSeatSerial: Int = 0

    private struct ShadowPoolDiagnosticState {
        var initialized = false
        var updateWasSkipped = false
        var lastSuccessfulRoundID: UInt64?
    }

    private var nextInventoryRoundID: UInt64 = 0
    private var reconcileOrdinalsByPID: [pid_t: UInt64] = [:]
    private var lastReconcileAtByPID: [pid_t: Date] = [:]
    private var shadowPoolDiagnosticsByPID: [pid_t: ShadowPoolDiagnosticState] = [:]
    private var heldLogDeduplicator = InventoryPhantomHeldDeduplicator()
    private var issueUnreadStreaks: [pid_t: IssueUnreadStreak] = [:]

    private struct PendingEventRead {
        let token: UInt64
        let mutationGeneration: UInt64
        let identity: ScanAdmissionDecision.ProcessIdentity
        let source: InventoryReconcileSource
        var absenceProbes: [AbsentSeatProbeRequest] = []
    }

    private var nextEventReadToken: UInt64 = 0
    private var pendingEventReads: [pid_t: PendingEventRead] = [:]
    private var trailingEventSources: [pid_t: InventoryReconcileSource] = [:]
    private var mutationGenerations: [pid_t: UInt64] = [:]

    private let reader: any AppTrackerWindowReading
    private let processProvider: any AppTrackerProcessProviding
    private let cgSnapshotProvider: @Sendable () -> AppTrackerCGWindowSnapshot
    private let onScreenWindowIDsProvider: @Sendable () -> Set<CGWindowID>?
    private let eventAXAsyncEnabled: Bool
    /// 5초 주기 대조의 AX 제한 시간. 기본 100ms의 백그라운드 일괄 조회.
    /// DOCK_RECONCILE_AX_TIMEOUT_MS=0 또는 DOCK_EVENT_AX_ASYNC=0이면 기존 메인 스레드 무제한 조회 사용.
    private let periodicReconcileTimeout: TimeInterval?
    /// 일괄 조회에만 적용하는 주기 대조 생략 설정. DOCK_RECONCILE_SKIP=0이면 비활성화.
    private let reconcileSkipEnabled: Bool
    private let uptimeProvider: () -> TimeInterval
    /// 화면 구성 변경 시 갱신하는 DisplayTopologyStore의 화면 표. 테스트는 고정값 주입.
    private let displayTableProvider: @MainActor () -> WindowDisplayAttribution.Table
    private var displayTable: WindowDisplayAttribution.Table
    private var screenParametersObserver: NSObjectProtocol?

    /// PID별 주기 조회 생략 상태. 출처와 무관하게 성공한 전체 조회에서 갱신.
    /// AX·workspace 이벤트로 변경 표시하며, 2Hz 전면 조회가 최신이면 주기 조회 생략 가능.
    private struct ReconcileGateState {
        var lastCGIDs: Set<CGWindowID>
        var lastFullReadUptime: TimeInterval
        var dirty: Bool
        var lastReadWasUnread: Bool
        var lastRoundChanged: Bool
        /// 직전 전체 조회에서 화면에 보인 좌석 ID. 알림 없이 숨겨져도 변화 시 즉시 재조회.
        var lastSeatOnScreenIDs: Set<CGWindowID>
    }

    private var gateStates: [pid_t: ReconcileGateState] = [:]

    /// 모든 앱 활성화 알림으로 유지하는 전면 PID 캐시. .regular 여부와 무관하게 실제 전면 반영.
    /// 5초마다 실제 조회로 보정하여 알림 누락 시 최대 5초 지연. DOCK_FRONTMOST_CACHE=0이면 매번 조회.
    private let frontmostCacheEnabled: Bool
    private var cachedFrontmostPID: pid_t?

    /// 5초 주기 조회와 별도로, AX 이벤트 조회에서만 재사용하는 CG 전체 창 목록.
    private var cgSnapshotCache: CGWindowSnapshotCache

    /// 후보 보충 검색의 생략 상태. 합격 창이 없다는 확인 결과만 기억.
    /// 앱 시작 알림으로 변경 표시하고 60초 전체 검색으로 보정. DOCK_SCAN_GATE=0이면 비활성화.
    private let scanGateEnabled: Bool
    private var scanMemos: [pid_t: ScanProbeGateDecision.Memo] = [:]
    private var scanDirtyPIDs: Set<pid_t> = []
    private var lastFullScanUptime: TimeInterval?
    /// 보충 검색 후보의 PID·bundleID 캐시. 앱별 LaunchServices 동기 호출의 반복 방지.
    /// 앱 시작·종료·등록 또는 60초 전체 검색 때 재구성. 생존·프로세스 세대는 검색 시 재확인.
    private var scanCandidateCache: [(pid: pid_t, bundleID: String?)]?
    #if DEBUG
    /// 실제 AXObserver를 만들 수 없는 테스트 PID의 알림 관측 여부 대체값.
    private var observerActiveOverridesForTesting: [pid_t: Bool] = [:]
    #endif
    /// 제한 시간이 있는 백그라운드 조회에서만 적용하는 DOCK_ABSENT_SEAT_RELEASE 설정.
    private let absentSeatReleaseEnabled: Bool
    private let absentSeatProber: any AbsentSeatProbing
    /// 다음 5초 주기 전에 실행할 누락 확인 타이머. PID마다 하나로 병합.
    private var absenceProbeTimers: [pid_t: DispatchWorkItem] = [:]
    #if DEBUG
    private var subscribedElementOverridesForTesting:
        [pid_t: [CGWindowID: (element: AXUIElement, instanceID: UInt64)]] = [:]
    #endif
    private let windowEligibility = AppTrackerWindowEligibility()
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "app-tracker")
    private let inventoryLog: WindowInventoryAnomalyLog
    private let issueLog: IssueLog
    #if DEBUG
    private var admissionAppsForTesting: [NSRunningApplication]?
    #endif

    private var runningApplications: [NSRunningApplication] {
        #if DEBUG
        if let admissionAppsForTesting { return admissionAppsForTesting }
        #endif
        return NSWorkspace.shared.runningApplications
    }

    private func runningApplication(pid: pid_t) -> NSRunningApplication? {
        #if DEBUG
        if let admissionAppsForTesting {
            return admissionAppsForTesting.first { $0.processIdentifier == pid }
        }
        #endif
        return NSRunningApplication(processIdentifier: pid)
    }

    init(
        inventoryLog: WindowInventoryAnomalyLog = WindowInventoryAnomalyLog(),
        issueLog: IssueLog = .shared,
        reader: any AppTrackerWindowReading = AXWindowReader(),
        processProvider: any AppTrackerProcessProviding = LiveAppTrackerProcessProvider(),
        cgSnapshotProvider: @escaping @Sendable () -> AppTrackerCGWindowSnapshot = {
            AppTrackerCGWindowSnapshot.capture()
        },
        onScreenWindowIDsProvider: @escaping @Sendable () -> Set<CGWindowID>? = {
            AppTrackerCGWindowSnapshot.captureOnScreenWindowIDs()
        },
        eventAXAsyncEnabled: Bool = DebugSwitch.eventAxAsync.isEnabled(in: ProcessInfo.processInfo.environment),
        periodicAXTimeoutMS: Int = Int(
            DebugSwitch.reconcileAxTimeoutMs.value(in: ProcessInfo.processInfo.environment) ?? ""
        ) ?? 100,
        reconcileSkipEnabled: Bool = DebugSwitch.reconcileSkip.isEnabled(in: ProcessInfo.processInfo.environment),
        scanGateEnabled: Bool = DebugSwitch.scanGate.isEnabled(in: ProcessInfo.processInfo.environment),
        frontmostCacheEnabled: Bool = DebugSwitch.frontmostCache.isEnabled(in: ProcessInfo.processInfo.environment),
        cgSnapshotReuseEnabled: Bool = DebugSwitch.cgSnapshotReuse.isEnabled(in: ProcessInfo.processInfo.environment),
        absentSeatReleaseEnabled: Bool = DebugSwitch.absentSeatRelease.isEnabled(
            in: ProcessInfo.processInfo.environment
        ),
        absentSeatProber: any AbsentSeatProbing = LiveAbsentSeatProber(),
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        displayTableProvider: @escaping @MainActor () -> WindowDisplayAttribution.Table = { .empty }
    ) {
        self.inventoryLog = inventoryLog
        self.issueLog = issueLog
        self.displayTableProvider = displayTableProvider
        self.displayTable = displayTableProvider()
        self.reader = reader
        self.processProvider = processProvider
        self.cgSnapshotProvider = cgSnapshotProvider
        self.onScreenWindowIDsProvider = onScreenWindowIDsProvider
        self.eventAXAsyncEnabled = eventAXAsyncEnabled
        self.periodicReconcileTimeout = periodicAXTimeoutMS > 0 ? TimeInterval(periodicAXTimeoutMS) / 1000.0 : nil
        self.reconcileSkipEnabled = reconcileSkipEnabled
        self.scanGateEnabled = scanGateEnabled
        self.frontmostCacheEnabled = frontmostCacheEnabled
        self.cgSnapshotCache = CGWindowSnapshotCache(reuseEnabled: cgSnapshotReuseEnabled)
        self.absentSeatReleaseEnabled = absentSeatReleaseEnabled && eventAXAsyncEnabled
        self.absentSeatProber = absentSeatProber
        self.uptimeProvider = uptimeProvider
    }

    /// workspace·화면 알림을 구독하고 초기 등록과 주기 조회 시작.
    func start() {
        guard workspaceObservers.isEmpty else { return }
        let generation = lifecycleGeneration
        let info = Bundle.main.infoDictionary
        inventoryLog.record(
            .sessionStart(
                InventorySessionStartPayload(
                    version: info?["CFBundleShortVersionString"] as? String,
                    build: info?["CFBundleVersion"] as? String,
                    processID: ProcessInfo.processInfo.processIdentifier,
                    operatingSystem: ProcessInfo.processInfo.operatingSystemVersionString
                )
            )
        )
        // 초기 조회 중 시작·종료 알림을 놓치지 않도록 구독을 먼저 등록. 중복 앱은 addApp에서 차단.
        subscribeWorkspaceNotifications()
        // TaskbarScreenOrchestrator가 공용 화면 표를 갱신하도록 다음 메인 처리 순서까지 대기.
        screenParametersObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.handleScreenParametersChanged()
            }
        }
        displayTable = displayTableProvider()
        seedRunningApps()
        startReconcileTimer()
        startFrontmostPollTimer()
        // 초기 제한 시간 내 읽지 못한 앱을 네 차례의 제한 시간 보충 검색으로 등록.
        for delay in [0.5, 1.0, 2.0, 4.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.lifecycleGeneration == generation else { return }
                self.scanNonAdmittedApps()
            }
        }
    }

    /// 관측과 예약 작업을 정리하고 이전 세대의 비동기 결과 반영 차단.
    func stop() {
        lifecycleGeneration &+= 1
        isScanningCandidates = false
        for task in nonRegularEvictionTasks.values { task.cancel() }
        nonRegularEvictionTasks.removeAll()
        for item in absenceProbeTimers.values { item.cancel() }
        absenceProbeTimers.removeAll()
        retryCandidates.removeAll()
        retryFlushScheduled = false
        cgSnapshotCache.clear()
        lastOnScreenCGIDs.removeAll()
        reconcileTimer?.invalidate()
        reconcileTimer = nil
        frontmostPollTimer?.invalidate()
        frontmostPollTimer = nil
        if let screenParametersObserver {
            NotificationCenter.default.removeObserver(screenParametersObserver)
            self.screenParametersObserver = nil
        }
        for obs in workspaceObservers {
            NSWorkspace.shared.notificationCenter.removeObserver(obs)
        }
        workspaceObservers.removeAll()
        for obs in observers.values { obs.stop() }
        observers.removeAll()
        apps.removeAll()
        lastAdmissionVerdictByPID.removeAll()
        issueUnreadStreaks.removeAll()
        appOrder.removeAll()
        destroyedCGIDs.removeAll()
        reconcileOrdinalsByPID.removeAll()
        lastReconcileAtByPID.removeAll()
        shadowPoolDiagnosticsByPID.removeAll()
        heldLogDeduplicator.removeAll()
        pendingEventReads.removeAll()
        trailingEventSources.removeAll()
        mutationGenerations.removeAll()
        gateStates.removeAll()
        scanMemos.removeAll()
        scanDirtyPIDs.removeAll()
        lastFullScanUptime = nil
        scanCandidateCache = nil
        cachedFrontmostPID = nil
        snapshot = .empty
        inventoryLog.flush()
    }

    // MARK: - 창 소멸 기록과 추적 이력

    /// 최근 파괴 알림의 유효 기간 안에 있는 창 ID인지 확인.
    private func isTombstoned(_ cgID: CGWindowID) -> Bool {
        guard let removedAt = destroyedCGIDs[cgID] else { return false }
        return Date().timeIntervalSince(removedAt) <= Self.tombstoneTTL
    }

    /// 재사용 가능한 CG ID가 오래 차단되지 않도록 만료된 파괴 기록 제거.
    private func purgeStaleTombstones() {
        let now = Date()
        destroyedCGIDs = destroyedCGIDs.filter { _, date in
            now.timeIntervalSince(date) <= Self.tombstoneTTL
        }
    }

    /// 재사용될 수 있는 cgID를 모든 좌석 이력과 배경 탭 집합에서 제거.
    /// 파괴된 창의 ID를 새 창의 탭 이력으로 잘못 병합하지 않도록 PID와 무관하게 정리.
    private func purgeFromSeatHistories(_ cgID: CGWindowID) {
        for pid in appOrder {
            guard var app = apps[pid] else { continue }
            var touched = false
            if app.shadowTabCgIDs.remove(cgID) != nil { touched = true }
            for wid in app.windowOrder where app.windowsByID[wid]?.formerCgIDs.contains(cgID) == true {
                app.windowsByID[wid]?.formerCgIDs.remove(cgID)
                touched = true
            }
            if touched { apps[pid] = app }
        }
    }

    /// 같은 PID와 픽셀 단위 프레임의 키. 같은 물리 창에서 활성 탭이 바뀌었는지 확인.
    private func frameKey(_ pid: pid_t, _ bounds: CGRect?) -> String? {
        guard let b = bounds else { return nil }
        return
            "\(pid)|\(Int(b.origin.x.rounded())):\(Int(b.origin.y.rounded())):\(Int(b.size.width.rounded())):\(Int(b.size.height.rounded()))"
    }

    /// 앱의 합격 AX 창을 물리 창 하나당 좌석 하나로 대조.
    /// 탭 전환은 token을 유지하고 활성 cgID만 교체. 현재 탭 분리는 기존 프레임의 좌석과 분리된 새 좌석으로 처리.
    /// 최소화·숨김 창은 CG 존재 시 유지. 같은 프레임의 좌석이 여럿이면 오인 병합 방지를 위해 교체하지 않음.
    /// 좌석 구성이나 주요 속성이 바뀌면 true 반환.
    @discardableResult
    private func reconcileSeats(
        pid: pid_t,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        now: Date,
        source: InventoryReconcileSource,
        eligible: [AXWindowSnapshot],
        axReadOutcome: InventoryAXReadOutcome,
        readMode: InventoryReconcileReadMode,
        usedPreloadedAX: Bool = true,
        rawAXCgIDs: Set<CGWindowID>? = nil,
        absenceEvidence: [CGWindowID: AbsentSeatProbeEvidence] = [:]
    ) -> Bool {
        guard var app = apps[pid] else { return false }
        let cgIDs = cgSnapshot.allWindowIDs
        let onScreenCGIDs = cgSnapshot.onScreenWindowIDs
        let cgPidIDs = cgSnapshot.windowIDsByPID[pid] ?? []
        // 최소화 순간 모든 탭이 AX에 노출되어 현재 집합이 비므로 이전 회차의 배경 탭 집합 사용.
        let shadowPool = app.shadowTabCgIDs
        let unreadIssue = issueUnreadStreaks[pid, default: IssueUnreadStreak()].read(
            source: source,
            timed: readMode == .timed,
            unread: axReadOutcome.kind == .unread
        )
        issueLog.record(unreadIssue, bundleID: app.bundleIdentifier, at: now)
        if axReadOutcome.kind == .unread {
            // AX 조회 실패는 누락 근거가 아니므로 유예 시계·배경 탭 집합·유령 좌석 판단을 진행하지 않음.
            inventoryLog.record(
                .reconcileUnread(
                    InventoryReconcileUnreadPayload(
                        pid: pid,
                        bundleID: app.bundleIdentifier,
                        source: source,
                        readMode: readMode,
                        usedPreloadedAX: usedPreloadedAX,
                        errorCode: axReadOutcome.errorCode ?? AXError.failure.rawValue
                    )
                )
            )
            gateStates[pid]?.lastReadWasUnread = true
            return false
        }
        let reconcileContext =
            inventoryLog.isEnabled
            ? inventoryReconcileContext(
                pid: pid,
                source: source,
                now: now,
                usedPreloadedAX: usedPreloadedAX,
                axReadOutcome: axReadOutcome
            )
            : nil
        func fk(_ b: CGRect?) -> String? { frameKey(pid, b) }

        var eligibleByCgID: [CGWindowID: AXWindowSnapshot] = [:]
        for s in eligible { if let c = s.cgWindowID { eligibleByCgID[c] = s } }

        // 성공한 AX 조회의 요소만 동작 캐시에 반영. 최소화된 Safari 창처럼 AX에서만 빠진 요소는 유지.
        // 캐시 제거는 CG 목록 이탈·파괴 알림·프로세스 종료로 제한.
        if AXElementCache.isEnabled {
            for (c, s) in eligibleByCgID { elementCache.store(pid: pid, cgWindowID: c, element: s.element) }
            if !cgSnapshot.captureFailed { elementCache.retain(pid: pid, liveCGWindowIDs: cgIDs) }
        }

        let before = seatSignature(app)
        var usedEligible: Set<CGWindowID> = []
        var newOrder: [CGWindowID] = []
        var newByID: [CGWindowID: WindowEntry] = [:]
        let createdAtByToken = Dictionary(
            app.windowsByID.values.map { ($0.token, $0.createdAt) },
            uniquingKeysWith: { first, _ in first }
        )
        func place(_ e: WindowEntry) {
            newOrder.append(e.cgWindowID)
            newByID[e.cgWindowID] = e
        }
        // 좌석 이력은 CG 목록에 남은 ID만 계승하여 재사용 ID의 오인 병합 방지.
        // 이전 가시 이력 또는 이번 min=false 관측을 계승하여 실제 창을 유령 좌석과 구분.
        func make(
            token: String,
            _ s: AXWindowSnapshot,
            previousTitle: String? = nil,
            history: Set<CGWindowID> = [],
            wasEverVisible: Bool = false,
            previousDisplayUUID: String? = nil,
            previousHoldUntil: Date? = nil
        ) -> WindowEntry {
            // 보이는 좌석만 화면 귀속을 갱신. 최소화·숨김·이동 유지 기한 중에는 이전 화면 유지.
            // .distantFuture는 AX에서 실제 보이는 프레임을 확인해야 해제.
            let visible = !s.isMinimized && !app.isHidden
            let fresh = visible ? WindowDisplayAttribution.displayUUID(for: s.bounds, table: displayTable) : nil
            let sticky = previousHoldUntil == .distantFuture
            let held = !sticky && (previousHoldUntil.map { $0 > now } ?? false)
            let displayUUID: String?
            let holdUntil: Date?
            if sticky {
                displayUUID = fresh ?? previousDisplayUUID
                holdUntil = fresh == nil ? previousHoldUntil : nil
            } else if held {
                displayUUID = previousDisplayUUID
                holdUntil = previousHoldUntil
            } else {
                displayUUID = fresh ?? previousDisplayUUID
                holdUntil = nil
            }
            let formerIDs = history.subtracting([s.cgWindowID!])
            return WindowEntry(
                cgWindowID: s.cgWindowID!,
                token: token,
                title: s.titleRead.resolvedTitle(previousTitle: previousTitle),
                bounds: s.bounds,
                isMinimized: s.isMinimized,
                isFocused: s.isFocusedWindow,
                everSeenVisible: wasEverVisible || !s.isMinimized,
                formerCgIDs: cgSnapshot.captureFailed ? formerIDs : formerIDs.intersection(cgIDs),
                displayUUID: displayUUID,
                displayUUIDHoldUntil: holdUntil,
                createdAt: createdAtByToken[token] ?? now
            )
        }
        // 동일 프레임의 기존 좌석이 둘 이상이면 창 겹침으로 간주하여 탭 교체 생략.
        func seatsAtFrame(_ key: String) -> Int {
            app.windowOrder.filter { fk(app.windowsByID[$0]?.bounds) == key }.count
        }

        // 활성 cgID가 AX에 남은 형제 좌석 수. AX에서 빠진 유령 후보 자신은 제외.
        let axPresentSeatCount = app.windowOrder.filter { eligibleByCgID[$0] != nil }.count
        var healedSeats: [(cgID: CGWindowID, token: String, episodeID: UUID)] = []
        var releasedSeats: [(seat: WindowEntry, reason: InventorySeatReleasedReason)] = []
        var tearOutCgIDs: Set<CGWindowID> = []
        // 탭 병합으로 해제한 좌석의 이력은 소유 좌석이 배치된 뒤 Pass A 끝에서 반영.
        var mergedIntoOwner: [(cgID: CGWindowID, ownerActiveCgID: CGWindowID)] = []
        // TabMergeDecision에 넘길 형제 좌석의 프레임은 이번 AX 관측값 사용.
        func axPresentSeatsForMerge(excluding candidate: CGWindowID) -> [TabMergeDecision.AXPresentSeat] {
            app.windowOrder.compactMap { id in
                guard id != candidate, let snap = eligibleByCgID[id] else { return nil }
                return TabMergeDecision.AXPresentSeat(
                    activeCgID: id,
                    bounds: snap.bounds,
                    isMinimized: snap.isMinimized
                )
            }
        }

        // Pass A: 기존 좌석의 정체성을 유지할 수 있는지 확인.
        for cgID in app.windowOrder {
            guard var seat = app.windowsByID[cgID] else { continue }
            let X = seat.cgWindowID
            let seatKey = fk(seat.bounds)
            if let snapX = eligibleByCgID[X], !usedEligible.contains(X) {
                if inventoryLog.isEnabled, let episodeID = seat.absenceEpisodeID {
                    heldLogDeduplicator.clear(pid: pid, seatToken: seat.token, episodeID: episodeID)
                }
                InventoryAbsenceEpisode.clear(
                    absentSince: &seat.minAbsentSince,
                    episodeID: &seat.absenceEpisodeID
                )
                // 활성 창 X가 이동하고 기존 프레임에 Y가 나타나면 탭 분리 후보.
                // 사용자가 화면 간 이동 중이면 좌석이 X를 따라가야 하므로 유지 기한 동안 분리하지 않음.
                let moveHeld = seat.displayUUIDHoldUntil.map { $0 == .distantFuture || $0 > now } ?? false
                if let seatKey, fk(snapX.bounds) != seatKey, !moveHeld,
                    let Y = eligible.first(where: { s in
                        guard let c = s.cgWindowID, c != X, !usedEligible.contains(c) else { return false }
                        return fk(s.bounds) == seatKey
                    }), let yc = Y.cgWindowID
                {
                    // 기존 프레임의 좌석은 token을 유지하며 Y로 교체. 독립 창으로 분리된 X는 탭 이력에서 제외.
                    place(
                        make(
                            token: seat.token,
                            Y,
                            history: seat.formerCgIDs,
                            wasEverVisible: seat.everSeenVisible,
                            previousDisplayUUID: seat.displayUUID,
                            previousHoldUntil: seat.displayUUIDHoldUntil
                        )
                    )
                    usedEligible.insert(yc)
                    // 새 활성 탭의 파괴·최소화 알림도 구독.
                    subscribeWindow(pid: pid, element: Y.element, cgWindowID: yc, context: reconcileContext)
                    tearOutCgIDs.insert(X)
                    // 분리된 X는 미사용으로 남겨 Pass B에서 새 좌석 생성.
                } else {
                    // 일반 이동은 같은 활성 창 X의 좌석으로 유지.
                    if case .unread(let error) = snapX.titleRead, let reconcileContext {
                        inventoryLog.record(
                            .titleHeld(
                                InventoryTitleHeldPayload(
                                    context: reconcileContext,
                                    pid: pid,
                                    bundleID: app.bundleIdentifier,
                                    seatToken: seat.token,
                                    activeCgID: X,
                                    errorCode: error.rawValue
                                )
                            )
                        )
                    }
                    place(
                        make(
                            token: seat.token,
                            snapX,
                            previousTitle: seat.title,
                            history: seat.formerCgIDs,
                            wasEverVisible: seat.everSeenVisible,
                            previousDisplayUUID: seat.displayUUID,
                            previousHoldUntil: seat.displayUUIDHoldUntil
                        )
                    )
                    usedEligible.insert(X)
                    // 숨김·재표시 후 AX 요소가 바뀔 수 있어 유지되는 좌석도 구독 갱신.
                    // 이전 요소의 파괴 알림이 더 이상 오지 않아 좌석이 남는 상황 방지.
                    subscribeWindow(pid: pid, element: snapX.element, cgWindowID: X, context: reconcileContext)
                }
            } else {
                // AX에서 빠진 X의 기존 프레임에 새 활성 탭이 나타났는지 확인.
                if let seatKey, seatsAtFrame(seatKey) == 1,
                    let Y = eligible.first(where: { s in
                        guard let c = s.cgWindowID, !usedEligible.contains(c), app.windowsByID[c] == nil else {
                            return false
                        }
                        return fk(s.bounds) == seatKey
                    }), let yc = Y.cgWindowID
                {
                    if inventoryLog.isEnabled, let episodeID = seat.absenceEpisodeID {
                        heldLogDeduplicator.clear(pid: pid, seatToken: seat.token, episodeID: episodeID)
                    }
                    InventoryAbsenceEpisode.clear(
                        absentSince: &seat.minAbsentSince,
                        episodeID: &seat.absenceEpisodeID
                    )
                    // token을 유지하며 활성 탭 교체. 배경으로 전환한 X는 이력에 추가하고 파괴·CG 이탈은 make에서 제외.
                    var history = seat.formerCgIDs
                    if !isTombstoned(X) { history.insert(X) }
                    place(
                        make(
                            token: seat.token,
                            Y,
                            history: history,
                            wasEverVisible: seat.everSeenVisible,
                            previousDisplayUUID: seat.displayUUID,
                            previousHoldUntil: seat.displayUUIDHoldUntil
                        )
                    )
                    usedEligible.insert(yc)
                    // 교체된 활성 탭 Y에도 창 알림 구독. 마지막 탭을 닫은 뒤 CG에 남아도 파괴 알림으로 좌석 해제.
                    subscribeWindow(pid: pid, element: Y.element, cgWindowID: yc, context: reconcileContext)
                } else if cgSnapshot.captureFailed && !isTombstoned(X) {
                    // CG 조회 실패는 창이 사라졌다는 근거가 아니므로 기존 좌석과 이력 유지.
                    place(seat)
                } else if cgIDs.contains(X) && !isTombstoned(X) {
                    // AX에서 빠졌지만 CG에 남은 창은 마지막 최소화 상태와 앱 숨김 상태로 유지 경로 결정.
                    seat.formerCgIDs.formIntersection(cgIDs)  // CG에서 빠진 ID는 재사용 오인 방지를 위해 이력에서 제거.
                    if seat.isMinimized || app.isHidden {
                        InventoryAbsenceEpisode.beginIfNeeded(
                            absentSince: &seat.minAbsentSince,
                            episodeID: &seat.absenceEpisodeID,
                            now: now
                        )
                        let absentFor = now.timeIntervalSince(seat.minAbsentSince ?? now)
                        let evaluation = PhantomSeatDecision.evaluate(
                            everSeenVisible: seat.everSeenVisible,
                            axAbsentFor: absentFor,
                            threshold: Self.phantomReapGrace,
                            cgStillPresent: true,
                            axReadSawWindows: !eligible.isEmpty,
                            axPresentSiblingCount: axPresentSeatCount
                        )
                        // 가시 이력이 없고 AX 누락 유예·정상 조회·형제 좌석 조건을 만족한 유령 좌석만 해제.
                        // 실제 최소화·숨김 창은 가시 이력 또는 형제 조건으로 보호.
                        if evaluation.shouldRelease, let episodeID = seat.absenceEpisodeID {
                            healedSeats.append((X, seat.token, episodeID))
                            releasedSeats.append((seat, .phantomHealed))
                            if inventoryLog.isEnabled {
                                heldLogDeduplicator.clear(
                                    pid: pid,
                                    seatToken: seat.token,
                                    episodeID: episodeID
                                )
                            }
                        } else {
                            if let reconcileContext,
                                absentFor >= Self.phantomReapGrace,
                                let episodeID = seat.absenceEpisodeID,
                                heldLogDeduplicator.shouldRecord(
                                    pid: pid,
                                    seatToken: seat.token,
                                    episodeID: episodeID,
                                    reasons: evaluation.holdReasons
                                )
                            {
                                inventoryLog.record(
                                    .phantomHeld(
                                        InventoryPhantomHeldPayload(
                                            context: reconcileContext,
                                            pid: pid,
                                            bundleID: app.bundleIdentifier,
                                            seatToken: seat.token,
                                            activeCgID: X,
                                            absenceEpisodeID: episodeID,
                                            holdReasons: evaluation.holdReasons.map(\.rawValue).sorted(),
                                            appHidden: app.isHidden,
                                            everSeenVisible: seat.everSeenVisible,
                                            absentForMs: Int((absentFor * 1_000).rounded()),
                                            thresholdMs: Int((Self.phantomReapGrace * 1_000).rounded()),
                                            eligibleWindowCount: eligible.count,
                                            axPresentSiblingCount: axPresentSeatCount,
                                            bounds: seat.bounds.map(InventoryLogRect.init)
                                        )
                                    )
                                )
                            }
                            seat.isFocused = false
                            seat.absentProbe = nil
                            place(seat)  // 실제 최소화·앱 숨김 좌석 유지.
                        }
                    } else {
                        // 최소화·숨김 없이 AX에서 빠진 창은 먼저 다른 창의 배경 탭으로 병합되었는지 확인.
                        // 화면 비표시와 AX 형제 좌석의 동일 CG 프레임이 모두 필요.
                        let mergeVerdict = TabMergeDecision.verdict(
                            candidateIsOnScreen: onScreenCGIDs.contains(X),
                            candidateCGBounds: cgSnapshot.boundsByWindowID[X],
                            candidateSeatBounds: seat.bounds,
                            axPresentSeats: axPresentSeatsForMerge(excluding: X),
                            frameKey: fk
                        )
                        if case .release(let owner) = mergeVerdict {
                            releasedSeats.append((seat, .mergedIntoTabbedWindow))
                            if let owner { mergedIntoOwner.append((cgID: X, ownerActiveCgID: owner)) }
                        } else {
                            seat.isFocused = false
                            // AX 조회 성공만으로 창 목록의 완전성은 보장되지 않으므로 CG에 존재하는 좌석 유지.
                            // 파괴 알림 또는 AbsentSeatReleaseDecision의 죽은 요소 확인만 예외.
                            if applyAbsentSeatProbe(
                                seat: &seat,
                                pid: pid,
                                bundleID: app.bundleIdentifier,
                                isOnScreen: onScreenCGIDs.contains(X),
                                rawAXCgIDs: rawAXCgIDs,
                                evidence: absenceEvidence[X],
                                context: reconcileContext
                            ) {
                                releasedSeats.append((seat, .hiddenWithoutDestroy))
                            } else {
                                place(seat)
                            }
                        }
                    }
                } else {
                    // CG 목록에서도 사라진 좌석은 닫힌 창으로 해제.
                    releasedSeats.append((seat, .leftCGList))
                }
            }
        }

        // Pass B: 미등록 합격 창과 분리된 탭에 새 좌석 배정. token은 cgID와 무관한 증가 번호 사용.
        // 최소화 시 노출되는 배경 탭은 이력·이전 배경 집합·정확한 프레임·화면 밖 동일 크기로 병합 판단.
        // 소유 좌석이 하나일 때만 탭 이력 학습. 최소화되지 않은 동일 프레임 창은 별도 좌석 유지.
        // Pass A의 병합 이력을 먼저 반영하여 같은 회차의 최소화 탭에도 적용.
        for merged in mergedIntoOwner {
            newByID[merged.ownerActiveCgID]?.formerCgIDs.insert(merged.cgID)
        }
        var placedForFold: [TabFoldDecision.PlacedSeat] = newOrder.compactMap { id in
            guard let e = newByID[id] else { return nil }
            return TabFoldDecision.PlacedSeat(
                activeCgID: e.cgWindowID,
                bounds: e.bounds,
                isMinimized: e.isMinimized,
                formerCgIDs: e.formerCgIDs
            )
        }
        for s in eligible {
            guard let c = s.cgWindowID, !usedEligible.contains(c), newByID[c] == nil else { continue }
            let verdict = TabFoldDecision.verdict(
                candidateCgID: c,
                candidateBounds: s.bounds,
                candidateIsMinimized: s.isMinimized,
                candidateIsOnScreen: cgSnapshot.captureFailed ? nil : onScreenCGIDs.contains(c),
                candidateIsKnownShadow: shadowPool.contains(c),
                placedSeats: placedForFold,
                frameKey: fk
            )
            switch verdict {
            case .fold(let owner, _):
                usedEligible.insert(c)  // 배경 탭은 기존 좌석에 병합.
                if let owner { newByID[owner]?.formerCgIDs.insert(c) }  // 소유자가 하나인 탭만 이력 학습.
            case .newSeat:
                let hadPlacedSeat = !placedForFold.isEmpty
                if s.isMinimized, !placedForFold.isEmpty {
                    // 기존 좌석이 있는데 최소화 후보의 병합 조건이 모두 실패하면 잠재적 카드 분리 지점 기록.
                    // 초기 최소화 창처럼 기존 좌석이 없는 정상 생성은 기록하지 않음.
                    let cand =
                        s.bounds.map { "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.width))x\(Int($0.height))" }
                        ?? "nil"
                    let placedDesc = placedForFold.map { p in
                        let b =
                            p.bounds.map {
                                "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.width))x\(Int($0.height))"
                            } ?? "nil"
                        return "(cg=\(p.activeCgID) min=\(p.isMinimized) b=[\(b)] hist=\(p.formerCgIDs.sorted()))"
                    }.joined(separator: " ")
                    print(
                        "[tabfold] 分裂点 pid=\(pid) 为 min 窗口新建座位 cg=\(c) b=[\(cand)] onScreen=\(onScreenCGIDs.contains(c)) shadow=\(shadowPool.contains(c)) pool=\(shadowPool.count) placed=\(placedDesc)"
                    )
                    issueLog.record(
                        IssueEvent.tabFoldSplit(
                            isMinimized: s.isMinimized,
                            hasPlacedSeat: hadPlacedSeat,
                            createdNewSeat: true
                        ),
                        bundleID: app.bundleIdentifier,
                        at: now
                    )
                }
                nextSeatSerial += 1
                let entry = make(token: "tabgrp-\(pid)-s\(nextSeatSerial)", s)
                issueLog.record(
                    IssueEvent.seatCreatedBySweep(
                        alreadyTracked: true,
                        source: source,
                        isNewSeat: true
                    ),
                    bundleID: app.bundleIdentifier,
                    at: now
                )
                if let reconcileContext {
                    let isOnScreen = onScreenCGIDs.contains(c)
                    let creationReason = InventorySeatCreationReason.classify(
                        hasPlacedSeat: hadPlacedSeat,
                        isTearOut: tearOutCgIDs.contains(c),
                        isMinimized: s.isMinimized,
                        isOnScreen: isOnScreen
                    )
                    let relations: [InventorySeatRelation] = newOrder.compactMap { id in
                        guard let existing = newByID[id] else { return nil }
                        let exactFrame = fk(existing.bounds) != nil && fk(existing.bounds) == fk(s.bounds)
                        let nearbyFrame: Bool
                        if let lhs = existing.bounds, let rhs = s.bounds {
                            nearbyFrame = WindowFrameMatchPolicy.areClose(lhs, rhs)
                        } else {
                            nearbyFrame = false
                        }
                        let sizeMatches: Bool
                        if let lhs = existing.bounds, let rhs = s.bounds {
                            sizeMatches = abs(lhs.width - rhs.width) < 3 && abs(lhs.height - rhs.height) < 3
                        } else {
                            sizeMatches = false
                        }
                        return InventorySeatRelation(
                            seatToken: existing.token,
                            activeCgID: existing.cgWindowID,
                            isMinimized: existing.isMinimized,
                            everSeenVisible: existing.everSeenVisible,
                            bounds: existing.bounds.map(InventoryLogRect.init),
                            formerCgIDs: existing.formerCgIDs.sorted(),
                            formerContainsCandidate: existing.formerCgIDs.contains(c),
                            normalizedTitleMatches: WindowInventoryDiagnosticRelations.normalizedTitlesMatch(
                                existing.title,
                                s.title
                            ),
                            exactFrameMatches: exactFrame,
                            nearbyFrameMatches: nearbyFrame,
                            sizeMatches: sizeMatches
                        )
                    }
                    inventoryLog.record(
                        .seatCreated(
                            InventorySeatCreatedPayload(
                                context: reconcileContext,
                                pid: pid,
                                bundleID: app.bundleIdentifier,
                                seatToken: entry.token,
                                activeCgID: c,
                                creationReason: creationReason,
                                isMinimized: s.isMinimized,
                                isOnScreen: isOnScreen,
                                isFocused: s.isFocusedWindow,
                                appHidden: app.isHidden,
                                bounds: s.bounds.map(InventoryLogRect.init),
                                candidateKnownShadow: shadowPool.contains(c),
                                eligibleWindowCount: eligible.count,
                                minimizedEligibleCount: eligible.filter(\.isMinimized).count,
                                onScreenEligibleCount: eligible.compactMap(\.cgWindowID).filter {
                                    onScreenCGIDs.contains($0)
                                }.count,
                                cgWindowCount: cgPidIDs.count,
                                eligibleCgIDs: eligible.compactMap(\.cgWindowID).sorted(),
                                cgWindowIDs: cgPidIDs.sorted(),
                                shadowPool: shadowPool.sorted(),
                                existingSeats: relations
                            )
                        )
                    )
                }
                place(entry)
                subscribeWindow(pid: pid, element: s.element, cgWindowID: c, context: reconcileContext)
                placedForFold.append(
                    TabFoldDecision.PlacedSeat(
                        activeCgID: entry.cgWindowID,
                        bounds: entry.bounds,
                        isMinimized: entry.isMinimized,
                        formerCgIDs: entry.formerCgIDs
                    )
                )
            }
        }

        // 유령 좌석 해제 후 AX 형제 좌석이 하나일 때만 ID 이력 학습. 여러 후보이면 배경 탭 집합으로 처리.
        if !healedSeats.isEmpty {
            let axPresentPlaced = newOrder.filter { eligibleByCgID[$0] != nil }
            let ownerCandidates = axPresentPlaced.compactMap { cgID -> InventoryPhantomOwner? in
                guard let token = newByID[cgID]?.token else { return nil }
                return InventoryPhantomOwner(seatToken: token, activeCgID: cgID)
            }
            let owner = InventoryPhantomOwnerResolution.uniqueOwner(from: ownerCandidates)
            for healed in healedSeats {
                if let owner {
                    newByID[owner.activeCgID]?.formerCgIDs.insert(healed.cgID)
                }
                if let reconcileContext {
                    inventoryLog.record(
                        .phantomHealed(
                            InventoryPhantomHealedPayload(
                                context: reconcileContext,
                                pid: pid,
                                bundleID: app.bundleIdentifier,
                                releasedSeatToken: healed.token,
                                releasedActiveCgID: healed.cgID,
                                absenceEpisodeID: healed.episodeID,
                                ownerSeatToken: owner?.seatToken,
                                ownerActiveCgID: owner?.activeCgID,
                                ownerCandidateCount: ownerCandidates.count
                            )
                        )
                    )
                }
                let ownerDescription = owner.map { String($0.activeCgID) } ?? "无(歧义)"
                print("[tabheal] 自愈 pid=\(pid) 释放幽灵座位 cg=\(healed.cgID) 归入=\(ownerDescription)")
                issueLog.record(IssueEvent.phantomHealed(didHeal: true), bundleID: app.bundleIdentifier, at: now)
            }
        }

        for released in releasedSeats {
            issueLog.record(
                IssueEvent.seatReleasedEarly(
                    released.seat,
                    reason: released.reason,
                    hasDestroyEvidence: isTombstoned(released.seat.cgWindowID),
                    at: now
                ),
                bundleID: app.bundleIdentifier,
                at: now
            )
            let snapshot = inventorySeatReleaseSnapshot(app: app, seats: [released.seat])
            for payload in InventorySeatReleasePlan.payloads(
                for: snapshot,
                reason: released.reason,
                context: reconcileContext
            ) {
                inventoryLog.record(.seatReleased(payload))
            }
        }

        // 다음 회차의 배경 탭 집합 갱신. AX가 비고 CG에 창이 남은 불확실한 회차는 이전 집합 유지.
        // CG 이탈·min=false 노출은 제외하고, CG에만 남으면서 좌석 활성 ID가 아닌 창은 추가.
        // 최소화 순간 min=true로 AX에 나타난 탭은 집합에 유지.
        let shouldUpdateShadowPool = !cgSnapshot.captureFailed && (!eligible.isEmpty || cgPidIDs.isEmpty)
        if shouldUpdateShadowPool {
            var pool = app.shadowTabCgIDs
            pool.formIntersection(cgPidIDs)
            for s in eligible { if let c = s.cgWindowID, !s.isMinimized { pool.remove(c) } }
            pool.formUnion(cgPidIDs.subtracting(eligibleByCgID.keys).subtracting(newOrder))
            app.shadowTabCgIDs = pool

            if let reconcileContext {
                var diagnostic = shadowPoolDiagnosticsByPID[pid] ?? ShadowPoolDiagnosticState()
                func recordShadowPool(_ status: InventoryShadowPoolStatus) {
                    inventoryLog.record(
                        .shadowPoolState(
                            InventoryShadowPoolPayload(
                                context: reconcileContext,
                                pid: pid,
                                bundleID: app.bundleIdentifier,
                                status: status,
                                previousSuccessfulRoundID: diagnostic.lastSuccessfulRoundID,
                                before: shadowPool.sorted(),
                                after: pool.sorted(),
                                added: pool.subtracting(shadowPool).sorted(),
                                removed: shadowPool.subtracting(pool).sorted(),
                                eligibleWindowCount: eligible.count,
                                cgWindowCount: cgPidIDs.count
                            )
                        )
                    )
                }
                if !diagnostic.initialized {
                    recordShadowPool(.initialized)
                }
                if diagnostic.updateWasSkipped {
                    recordShadowPool(.resumed)
                } else if diagnostic.initialized, pool != shadowPool {
                    recordShadowPool(.changed)
                }
                diagnostic.initialized = true
                diagnostic.updateWasSkipped = false
                diagnostic.lastSuccessfulRoundID = reconcileContext.roundID
                shadowPoolDiagnosticsByPID[pid] = diagnostic
            }
        } else if let reconcileContext {
            var diagnostic = shadowPoolDiagnosticsByPID[pid] ?? ShadowPoolDiagnosticState()
            if !diagnostic.updateWasSkipped {
                inventoryLog.record(
                    .shadowPoolState(
                        InventoryShadowPoolPayload(
                            context: reconcileContext,
                            pid: pid,
                            bundleID: app.bundleIdentifier,
                            status: .updateSkipped,
                            previousSuccessfulRoundID: diagnostic.lastSuccessfulRoundID,
                            before: shadowPool.sorted(),
                            after: shadowPool.sorted(),
                            added: [],
                            removed: [],
                            eligibleWindowCount: eligible.count,
                            cgWindowCount: cgPidIDs.count
                        )
                    )
                )
            }
            diagnostic.updateWasSkipped = true
            shadowPoolDiagnosticsByPID[pid] = diagnostic
        }

        // cgID 재사용 방지를 위한 구독 정리. 현재 좌석과 AX 창은 CG 촬영보다 늦게 생길 수 있어 유지.
        if !cgSnapshot.captureFailed, let observer = observers[pid] {
            let dropped = observer.retainSubscriptions(
                keep: cgIDs.union(newOrder).union(eligibleByCgID.keys)
            )
            if inventoryLog.isEnabled {
                for entry in dropped {
                    recordSubscriptionEvent(
                        InventoryWindowSubscriptionPayload(
                            event: .leftCG,
                            context: reconcileContext,
                            flushID: nil,
                            pid: pid,
                            bundleID: app.bundleIdentifier,
                            cgWindowID: entry.cgWindowID,
                            instanceID: entry.instanceID
                        )
                    )
                }
            }
        }

        let hadSeats = !app.windowOrder.isEmpty
        app.windowOrder = newOrder
        app.windowsByID = newByID
        apps[pid] = app
        let changed = seatSignature(app) != before
        // 마지막 좌석이 사라지면 .regular 정책을 재확인하여 .accessory 앱의 빈 실행 카드 제거.
        if hadSeats, newOrder.isEmpty { scheduleNonRegularEviction(pid: pid) }
        guard !cgSnapshot.captureFailed else {
            gateStates.removeValue(forKey: pid)
            return changed
        }
        gateStates[pid] = ReconcileGateState(
            lastCGIDs: cgPidIDs,
            lastFullReadUptime: uptimeProvider(),
            dirty: false,
            lastReadWasUnread: false,
            lastRoundChanged: changed || app.shadowTabCgIDs != shadowPool,
            lastSeatOnScreenIDs: Set(newOrder).intersection(onScreenCGIDs)
        )
        return changed
    }

    /// AX에서 빠졌으나 CG에 남은 비최소화·비숨김 좌석의 누락 확인. 해제 판정이면 true 반환.
    /// 원본 AX ID를 가진 조회만 후보 생성. 원본 AX 존재·화면 표시·미구독 창은 후보에서 제외.
    private func applyAbsentSeatProbe(
        seat: inout WindowEntry,
        pid: pid_t,
        bundleID: String?,
        isOnScreen: Bool,
        rawAXCgIDs: Set<CGWindowID>?,
        evidence: AbsentSeatProbeEvidence?,
        context: InventoryReconcileContext?
    ) -> Bool {
        guard absentSeatReleaseEnabled, let rawAXCgIDs else { return false }
        let cgID = seat.cgWindowID
        guard !isOnScreen, !rawAXCgIDs.contains(cgID),
            let handle = subscribedElement(pid: pid, cgWindowID: cgID)
        else {
            seat.absentProbe = nil
            return false
        }
        let now = uptimeProvider()
        var probe = seat.absentProbe ?? AbsentSeatProbeState(nextProbeUptime: now)
        defer { seat.absentProbe = probe }
        guard let evidence else { return false }

        let firstHiddenAgeMs = probe.firstHidden.map { Int(((now - $0.uptime) * 1_000).rounded()) }
        let verdict = AbsentSeatReleaseDecision.verdict(
            AbsentSeatReleaseDecision.Input(
                evidenceMatchesSeat: evidence.request.seatToken == seat.token
                    && evidence.request.cgWindowID == cgID
                    && evidence.request.instanceID == handle.instanceID,
                element: evidence.element,
                spaces: evidence.spaces,
                firstHidden: probe.firstHidden,
                cgWindowID: cgID,
                instanceID: evidence.request.instanceID,
                now: now
            )
        )
        switch verdict {
        case .release:
            break
        case .markFirst:
            probe.firstHidden = AbsentSeatProbeState.FirstHiddenMark(
                uptime: now,
                cgWindowID: cgID,
                instanceID: evidence.request.instanceID
            )
            probe.nextProbeUptime = now + AbsentSeatReleaseDecision.confirmMinInterval
        case .holdMark:
            if let first = probe.firstHidden {
                probe.nextProbeUptime = first.uptime + AbsentSeatReleaseDecision.confirmMinInterval
            }
        case .notHidden:
            probe.firstHidden = nil
        }
        recordAbsenceProbe(
            evidence: evidence,
            verdict: verdict,
            pid: pid,
            bundleID: bundleID,
            context: context,
            firstHiddenAgeMs: firstHiddenAgeMs
        )
        return verdict == .release
    }

    /// 창 누락 확인의 근거·판정·폐기 사유를 진단 로그로 기록.
    private func recordAbsenceProbe(
        evidence: AbsentSeatProbeEvidence,
        verdict: AbsentSeatReleaseDecision.Verdict?,
        discardReason: String? = nil,
        pid: pid_t,
        bundleID: String?,
        context: InventoryReconcileContext?,
        firstHiddenAgeMs: Int?
    ) {
        guard inventoryLog.isEnabled else { return }
        let element: String
        var minimized: Bool?
        var errorCode: Int32?
        switch evidence.element {
        case .dead:
            element = "dead"
            errorCode = AXError.invalidUIElement.rawValue
        case .alive(let value):
            element = "alive"
            minimized = value
        case .unknown(let code):
            element = "unknown"
            errorCode = code
        }
        let verdictName: String
        switch verdict {
        case .release: verdictName = "release"
        case .markFirst: verdictName = "markFirst"
        case .holdMark: verdictName = "holdMark"
        case .notHidden(let reason): verdictName = "notHidden:\(reason.rawValue)"
        case nil: verdictName = "discarded:\(discardReason ?? "unknown")"
        }
        inventoryLog.record(
            .absenceProbe(
                InventoryAbsenceProbePayload(
                    context: context,
                    pid: pid,
                    bundleID: bundleID,
                    seatToken: evidence.request.seatToken,
                    cgWindowID: evidence.request.cgWindowID,
                    instanceID: evidence.request.instanceID,
                    element: element,
                    elementMinimized: minimized,
                    elementErrorCode: errorCode,
                    windowSpaceIDs: evidence.windowSpaceIDs,
                    currentSpaceIDs: evidence.currentSpaceIDs.map { $0.sorted() },
                    spaceClass: evidence.spaces.rawValue,
                    verdict: verdictName,
                    probeCount: evidence.request.probeCount,
                    firstHiddenAgeMs: firstHiddenAgeMs
                )
            )
        )
    }

    /// 실제 구독 요소 또는 테스트 대체값으로 누락 확인 대상 조회.
    private func subscribedElement(pid: pid_t, cgWindowID: CGWindowID) -> (element: AXUIElement, instanceID: UInt64)? {
        #if DEBUG
        if let overrides = subscribedElementOverridesForTesting[pid] { return overrides[cgWindowID] }
        #endif
        return observers[pid]?.subscribedElement(cgWindowID: cgWindowID)
    }

    /// 기한이 이른 PID별 누락 확인 요청을 maxProbesPerRead까지 선택.
    /// 폐기된 결과가 즉시 재요청되지 않도록 완료 시점이 아닌 발송 시점에 예산 사용.
    private func takeDueAbsenceProbes(pid: pid_t) -> [AbsentSeatProbeRequest] {
        guard absentSeatReleaseEnabled, var app = apps[pid] else { return [] }
        let now = uptimeProvider()
        let due = app.windowOrder
            .compactMap { id -> (CGWindowID, AbsentSeatProbeState)? in
                guard let probe = app.windowsByID[id]?.absentProbe, probe.nextProbeUptime <= now else { return nil }
                return (id, probe)
            }
            .sorted { $0.1.nextProbeUptime < $1.1.nextProbeUptime }
            .prefix(AbsentSeatReleaseDecision.maxProbesPerRead)
        guard !due.isEmpty else { return [] }
        var requests: [AbsentSeatProbeRequest] = []
        for (cgID, state) in due {
            guard let token = app.windowsByID[cgID]?.token,
                let handle = subscribedElement(pid: pid, cgWindowID: cgID)
            else {
                app.windowsByID[cgID]?.absentProbe = nil
                continue
            }
            var probe = state
            probe.probeCount += 1
            probe.nextProbeUptime = now + AbsentSeatReleaseDecision.backoff(afterDispatch: probe.probeCount)
            app.windowsByID[cgID]?.absentProbe = probe
            requests.append(
                AbsentSeatProbeRequest(
                    cgWindowID: cgID,
                    seatToken: token,
                    element: handle.element,
                    instanceID: handle.instanceID,
                    probeCount: probe.probeCount
                )
            )
        }
        apps[pid] = app
        return requests
    }

    /// 현재 PID에 실행 시점이 지난 창 누락 확인이 있는지 확인.
    private func hasDueAbsenceProbe(pid: pid_t) -> Bool {
        guard absentSeatReleaseEnabled, let app = apps[pid] else { return false }
        let now = uptimeProvider()
        return app.windowOrder.contains { (app.windowsByID[$0]?.absentProbe?.nextProbeUptime ?? .infinity) <= now }
    }

    /// 기한이 지난 누락 확인은 즉시 실행. 다음 5초 주기 전 기한이면 PID별 타이머 하나 예약.
    private func armAbsenceProbes(pid: pid_t) {
        cancelAbsenceProbeTimer(pid: pid)
        guard absentSeatReleaseEnabled, let app = apps[pid] else { return }
        guard let next = app.windowOrder.compactMap({ app.windowsByID[$0]?.absentProbe?.nextProbeUptime }).min() else {
            return
        }
        let delay = next - uptimeProvider()
        if delay <= 0 {
            scheduleEventRead(pid: pid, source: .absenceProbe)
            return
        }
        guard delay < 5 else { return }
        let item = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.absenceProbeTimers.removeValue(forKey: pid)
                self.armAbsenceProbes(pid: pid)
            }
        }
        absenceProbeTimers[pid] = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// 해당 PID의 다음 누락 확인 예약 취소.
    private func cancelAbsenceProbeTimer(pid: pid_t) {
        absenceProbeTimers.removeValue(forKey: pid)?.cancel()
    }

    /// 최소화·복원·생성·파괴·숨김·표시 이벤트가 오면 이전 숨김 확인 근거 초기화.
    private func clearFirstHiddenMarks(pid: pid_t) {
        guard var app = apps[pid] else { return }
        var touched = false
        for id in app.windowOrder where app.windowsByID[id]?.absentProbe?.firstHidden != nil {
            app.windowsByID[id]?.absentProbe?.firstHidden = nil
            touched = true
        }
        if touched { apps[pid] = app }
    }

    /// 성공한 대조 회차의 전역·앱별 순번과 이전 회차 간격 기록.
    private func inventoryReconcileContext(
        pid: pid_t,
        source: InventoryReconcileSource,
        now: Date,
        usedPreloadedAX: Bool,
        axReadOutcome: InventoryAXReadOutcome
    ) -> InventoryReconcileContext {
        nextInventoryRoundID += 1
        let ordinal = (reconcileOrdinalsByPID[pid] ?? 0) + 1
        let gapMs = lastReconcileAtByPID[pid].map {
            max(0, Int((now.timeIntervalSince($0) * 1_000).rounded()))
        }
        reconcileOrdinalsByPID[pid] = ordinal
        lastReconcileAtByPID[pid] = now
        return InventoryReconcileContext(
            roundID: nextInventoryRoundID,
            appReconcileOrdinal: ordinal,
            source: source,
            gapMs: gapMs,
            usedPreloadedAX: usedPreloadedAX,
            axReadOutcome: axReadOutcome
        )
    }

    /// PID 종료·제거 시 누락 구간과 대조 회차 진단 상태 정리.
    private func clearInventoryDiagnostics(pid: pid_t) {
        issueUnreadStreaks.removeValue(forKey: pid)
        lastAdmissionVerdictByPID.removeValue(forKey: pid)
        reconcileOrdinalsByPID.removeValue(forKey: pid)
        lastReconcileAtByPID.removeValue(forKey: pid)
        shadowPoolDiagnosticsByPID.removeValue(forKey: pid)
        heldLogDeduplicator.removeAll(pid: pid)
    }

    /// 현재 메모리의 좌석 순서와 상태를 해제 기록용으로 고정.
    private func inventorySeatReleaseSnapshot(
        app: AppEntry,
        seats: [WindowEntry]? = nil
    ) -> InventorySeatReleaseSnapshot {
        let selected = seats ?? app.windowOrder.compactMap { app.windowsByID[$0] }
        return InventorySeatReleaseSnapshot(
            pid: app.pid,
            bundleID: app.bundleIdentifier,
            appHidden: app.isHidden,
            seats: selected.map { entry in
                InventorySeatReleaseSnapshot.Seat(
                    seatToken: entry.token,
                    activeCgID: entry.cgWindowID,
                    isMinimized: entry.isMinimized,
                    isFocused: entry.isFocused,
                    everSeenVisible: entry.everSeenVisible,
                    bounds: entry.bounds
                )
            }
        )
    }

    /// 프로세스 소멸로 해제되는 모든 좌석을 기존 순서대로 기록.
    private func recordProcessGoneSeats(app: AppEntry) {
        let snapshot = inventorySeatReleaseSnapshot(app: app)
        for payload in InventorySeatReleasePlan.processGonePayloads(for: snapshot) {
            inventoryLog.record(.seatReleased(payload))
        }
    }

    /// 순서·token·제목·최소화·초점·화면 UUID의 변경 서명. 픽셀 좌표는 제외.
    private func seatSignature(_ app: AppEntry) -> String {
        app.windowOrder.map { id -> String in
            let e = app.windowsByID[id]
            return
                "\(id):\(e?.token ?? ""):\(e?.title ?? ""):\(e?.isMinimized == true ? 1 : 0):\(e?.isFocused == true ? 1 : 0):\(e?.displayUUID ?? "")"
        }.joined(separator: "|")
    }

    // MARK: - 창의 소유 화면 판정

    /// 이전 CG 주기가 제안한 화면 변경. 다음 주기에서도 같은 결과일 때 적용.
    private var pendingCGDisplayKeys: [CGWindowID: String] = [:]

    /// 5초마다 모든 가시 좌석의 CG 좌표로 화면 귀속 갱신. AX 조회 생략 PID도 포함.
    /// AX 프레임과 조회 생략 상태는 유지. 좌표나 겹치는 화면이 없으면 이전 귀속 유지.
    /// 최소화·복원 애니메이션 약 0.5초 동안 Dock으로 이동하는 CG 좌표는 실제 위치가 아니므로 두 연속 주기 일치 시 적용.
    private func refreshDisplayAttributionFromCG(_ cgSnapshot: AppTrackerCGWindowSnapshot) -> Bool {
        guard !cgSnapshot.boundsByWindowID.isEmpty, !displayTable.displays.isEmpty else { return false }
        let now = Date()
        var changed = false
        var pending: [CGWindowID: String] = [:]
        for pid in appOrder {
            guard let app = apps[pid], !app.isHidden else { continue }
            for cgID in app.windowOrder {
                guard let seat = app.windowsByID[cgID], !seat.isMinimized,
                    !(seat.displayUUIDHoldUntil.map { $0 > now } ?? false),
                    let rect = cgSnapshot.boundsByWindowID[cgID],
                    let key = WindowDisplayAttribution.displayUUID(for: rect, table: displayTable),
                    key != seat.displayUUID
                else { continue }
                guard pendingCGDisplayKeys[cgID] == key else {
                    pending[cgID] = key
                    continue
                }
                apps[pid]?.windowsByID[cgID]?.displayUUID = key
                changed = true
            }
        }
        pendingCGDisplayKeys = pending
        return changed
    }

    /// 화면 구성 변경 시 표를 교체하고 보이는 좌석의 저장된 AX 프레임으로 귀속 재계산.
    /// 계산할 수 없으면 기존 키 유지. AX 조회·CG 촬영은 수행하지 않음.
    private func handleScreenParametersChanged() {
        displayTable = displayTableProvider()
        let now = Date()
        var changed = false
        for pid in appOrder {
            guard let app = apps[pid], !app.isHidden else { continue }
            for cgID in app.windowOrder {
                guard let seat = app.windowsByID[cgID], !seat.isMinimized,
                    !(seat.displayUUIDHoldUntil.map { $0 > now } ?? false),
                    let key = WindowDisplayAttribution.displayUUID(for: seat.bounds, table: displayTable),
                    key != seat.displayUUID
                else { continue }
                apps[pid]?.windowsByID[cgID]?.displayUUID = key
                changed = true
            }
        }
        if changed { rebuildSnapshot(onScreenCGIDs: lastOnScreenCGIDs) }
    }

    /// AX 프레임 쓰기 중 이전 좌표가 도착하는 동안 화면 귀속을 유지할 기본 시간.
    static let displayMoveHold: TimeInterval = 1.5

    enum DisplayKeyHold { case none, brief, untilVisible }

    /// 창 없는 실행 카드 또는 실행 중 보존 카드를 옮기면 같은 bundle의 모든 PID에 대상 화면 기록.
    func noteNoWindowHome(bundleID: String, displayUUID: String) {
        guard !bundleID.isEmpty else { return }
        var changed = false
        var matched = 0
        for pid in appOrder where apps[pid]?.bundleIdentifier == bundleID {
            matched += 1
            guard apps[pid]?.lastWindowDisplayUUID != displayUUID else { continue }
            apps[pid]?.lastWindowDisplayUUID = displayUUID
            changed = true
        }
        if Self.displayTraceEnabled {
            displayTraceLogger.info(
                "noteNoWindowHome bundle=\(bundleID, privacy: .public) to=\(displayUUID, privacy: .public) matchedPIDs=\(matched) changed=\(changed)"
            )
        }
        if changed { rebuildSnapshot(onScreenCGIDs: lastOnScreenCGIDs) }
    }

    enum FailedMoveVerdict: Equatable { case rolledBack, pinnedToTarget, seatGone }

    /// 화면 이동의 AX 쓰기 실패 처리. 현재 화면에 보이는 창은 원래 화면으로 복원.
    /// 화면 밖 좌석은 이동할 창이 없으므로 대상 화면 배치를 유지.
    @discardableResult
    func resolveFailedWindowMove(
        pid: pid_t,
        cgWindowID: CGWindowID,
        target: String,
        previous: String?
    ) -> FailedMoveVerdict {
        guard apps[pid]?.windowsByID[cgWindowID] != nil else { return .seatGone }
        if lastOnScreenCGIDs.contains(cgWindowID) {
            noteWindowMoved(pid: pid, cgWindowID: cgWindowID, displayUUID: previous, hold: .none)
            return .rolledBack
        }
        noteWindowMoved(pid: pid, cgWindowID: cgWindowID, displayUUID: target, hold: .untilVisible)
        return .pinnedToTarget
    }

    private static let displayTraceEnabled = DebugSwitch.displayTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    private let displayTraceLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "display-trace")

    /// 사용자의 화면 간 창 이동을 즉시 화면 귀속에 반영. 등록된 좌석만 처리.
    /// .brief는 AX 쓰기 중 낡은 조회를 차단하고 .untilVisible은 AX 가시 관측까지 유지.
    /// 쓰기 실패 시 호출자가 .none과 이전 키로 복원하며 후속 AX·CG 조회로 보정.
    @discardableResult
    func noteWindowMoved(
        pid: pid_t,
        cgWindowID: CGWindowID,
        displayUUID: String?,
        hold: DisplayKeyHold = .brief
    ) -> Bool {
        guard let seat = apps[pid]?.windowsByID[cgWindowID] else { return false }
        let holdUntil: Date?
        switch hold {
        case .none: holdUntil = nil
        case .brief: holdUntil = Date().addingTimeInterval(Self.displayMoveHold)
        case .untilVisible: holdUntil = .distantFuture
        }
        apps[pid]?.windowsByID[cgWindowID]?.displayUUIDHoldUntil = holdUntil
        if Self.displayTraceEnabled {
            displayTraceLogger.info(
                "noteWindowMoved pid=\(pid) cg=\(cgWindowID) \(seat.displayUUID ?? "nil", privacy: .public) → \(displayUUID ?? "nil", privacy: .public) hold=\(String(describing: hold), privacy: .public)"
            )
        }
        guard seat.displayUUID != displayUUID else { return true }
        apps[pid]?.windowsByID[cgWindowID]?.displayUUID = displayUUID
        rebuildSnapshot(onScreenCGIDs: lastOnScreenCGIDs)
        return true
    }

    // MARK: - 실행 중인 앱의 초기 등록

    /// 실행 중 앱을 제한 시간 내 초기 조회하고 합격 창 또는 Finder 등록.
    private func seedRunningApps() {
        let milliseconds =
            DebugSwitch.seedAxTimeoutMs.value(in: ProcessInfo.processInfo.environment).flatMap(Int.init) ?? 100
        let timeout: TimeInterval? = milliseconds == 0 ? nil : TimeInterval(milliseconds) / 1_000
        let candidates = runningApplications.compactMap { app -> ScanAdmissionDecision.ProcessIdentity? in
            guard isRegularNonSelf(app), !app.isTerminated else { return nil }
            return processIdentity(pid: app.processIdentifier, bundleID: app.bundleIdentifier)
        }
        guard !candidates.isEmpty else { return }
        isScanningCandidates = true
        probeAdmissions(candidates, source: .seed, messagingTimeout: timeout)
    }

    // MARK: - NSWorkspace 알림 구독

    /// 앱 수명·가시성·활성화 알림을 현재 추적 세대에 연결.
    private func subscribeWorkspaceNotifications() {
        let generation = lifecycleGeneration
        let nc = NSWorkspace.shared.notificationCenter

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.handleAppLaunched(app)
                }
            }
        )

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.handleAppTerminated(pid: pid)
                }
            }
        )

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didHideApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.handleAppHidden(pid: pid)
                }
            }
        )

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didUnhideApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.handleAppUnhidden(pid: pid)
                }
            }
        )

        workspaceObservers.append(
            nc.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                else { return }
                let pid = app.processIdentifier
                Task { @MainActor [weak self] in
                    // 전면 캐시는 accessory·현재 앱도 반영. regular 필터는 앱 등록에만 적용.
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.cachedFrontmostPID = pid
                    self.handleAppActivated(app)
                }
            }
        )
    }

    // MARK: - 앱 상태 변경 알림 처리

    /// 시작된 일반 앱을 보충 등록하고 Finder는 재시작 이전 상태 교체.
    private func handleAppLaunched(_ app: NSRunningApplication) {
        guard isRegularNonSelf(app) else { return }
        scanDirtyPIDs.insert(app.processIdentifier)
        scanCandidateCache = nil
        if FinderWindowRules.isFinder(bundleIdentifier: app.bundleIdentifier) {
            // Finder 재시작 전 PID의 상태를 정리하고 새 PID로 등록.
            if let stalePID = appOrder.first(where: {
                FinderWindowRules.isFinder(bundleIdentifier: apps[$0]?.bundleIdentifier)
            }), stalePID != app.processIdentifier {
                observers[stalePID]?.stop()
                observers.removeValue(forKey: stalePID)
                apps.removeValue(forKey: stalePID)
                appOrder.removeAll { $0 == stalePID }
                clearInventoryDiagnostics(pid: stalePID)
                gateStates.removeValue(forKey: stalePID)
                cancelAbsenceProbeTimer(pid: stalePID)
                discardEventReads(pid: stalePID)
                elementCache.removeAll(pid: stalePID)
            }
            addApp(app)
            scheduleEventRead(pid: app.processIdentifier, source: .initialEnumeration)
            rebuildSnapshot()
            return
        }
        scheduleRetryAdmission(app: app, delays: [0.2, 0.5, 1.0, 2.0])
    }

    /// 활성화된 일반 앱을 등록하거나 기존 앱의 전면 강조 갱신.
    private func handleAppActivated(_ app: NSRunningApplication) {
        guard isRegularNonSelf(app) else { return }
        guard apps[app.processIdentifier] == nil else {
            markReconcileGateDirty(pid: app.processIdentifier)
            rebuildSnapshot()  // 전면 앱 변화에 맞춰 활성 강조 갱신.
            return
        }
        addApp(app)
        scheduleEventRead(pid: app.processIdentifier, source: .initialEnumeration)
        rebuildSnapshot()
    }

    /// 종료된 PID의 조회·구독·좌석을 정리하되 Finder의 빈 항목은 유지.
    private func handleAppTerminated(pid: pid_t) {
        cgSnapshotCache.invalidate()
        discardEventReads(pid: pid)
        observers[pid]?.stop()
        observers.removeValue(forKey: pid)
        if let app = apps[pid] { recordProcessGoneSeats(app: app) }
        clearInventoryDiagnostics(pid: pid)
        gateStates.removeValue(forKey: pid)
        cancelAbsenceProbeTimer(pid: pid)
        scanMemos.removeValue(forKey: pid)
        scanDirtyPIDs.remove(pid)
        scanCandidateCache = nil
        nonRegularEvictionTasks.removeValue(forKey: pid)?.cancel()

        // Finder는 launchd가 재시작하므로 빈 앱 항목을 유지하여 중간에 카드가 사라지지 않도록 처리.
        // 시작 알림에서 새 PID의 항목으로 교체.
        if FinderWindowRules.isFinder(bundleIdentifier: apps[pid]?.bundleIdentifier) {
            apps[pid]?.windowsByID = [:]
            apps[pid]?.windowOrder = []
            rebuildSnapshot()
            return
        }

        apps.removeValue(forKey: pid)
        appOrder.removeAll { $0 == pid }
        elementCache.removeAll(pid: pid)
        rebuildSnapshot()
    }

    /// 앱 숨김을 반영하고 이전 창 누락 확인 근거 초기화.
    private func handleAppHidden(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        apps[pid]?.isHidden = true
        rebuildSnapshot()
    }

    /// 앱 표시를 반영하고 이전 창 누락 확인 근거 초기화.
    private func handleAppUnhidden(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        apps[pid]?.isHidden = false
        rebuildSnapshot()
    }

    // MARK: - 추적할 앱의 등록과 재시도

    /// 추적 앱을 한 번만 등록하고 AX 알림 관측 연결.
    private func addApp(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard apps[pid] == nil else { return }
        cgSnapshotCache.invalidate()

        apps[pid] = AppEntry(
            pid: pid,
            bundleIdentifier: app.bundleIdentifier,
            appName: app.localizedName ?? app.bundleIdentifier ?? "\(pid)",
            activationPolicy: app.activationPolicy,
            executablePath: app.executableURL?.path,
            windowsByID: [:],
            windowOrder: [],
            isHidden: app.isHidden
        )
        appOrder.append(pid)
        mutationGenerations[pid, default: 0] &+= 1
        scanMemos.removeValue(forKey: pid)
        scanDirtyPIDs.remove(pid)
        scanCandidateCache = nil

        if AXIsProcessTrusted() {
            let obs = AppWindowObserver(pid: pid)
            obs.onWindowCreated = { [weak self] pid in self?.handleWindowCreated(pid: pid) }
            obs.onWindowDestroyed = { [weak self] pid, cgID in self?.handleWindowDestroyed(pid: pid, cgWindowID: cgID) }
            obs.onWindowMinimized = { [weak self] pid, cgID in self?.handleWindowMinimized(pid: pid, cgWindowID: cgID) }
            obs.onWindowDeminiaturized = { [weak self] pid, cgID in
                self?.handleWindowDeminiaturized(pid: pid, cgWindowID: cgID)
            }
            obs.onFocusedWindowChanged = { [weak self] pid in self?.handleFocusedWindowChanged(pid: pid) }
            obs.onTitleChanged = { [weak self] pid, cgID in self?.handleTitleChanged(pid: pid, cgWindowID: cgID) }
            obs.onSubscriptionDestroyNotified = { [weak self] pid, cgID, removedInstanceID in
                self?.noteSubscriptionDestroyNotified(pid: pid, cgWindowID: cgID, removedInstanceID: removedInstanceID)
            }
            obs.start()
            observers[pid] = obs
        }
    }

    /// 시작 직후 창이 늦게 생기는 앱을 재조회하고 세대·프로세스 신원 일치 시 등록.
    private func scheduleRetryAdmission(app: NSRunningApplication, delays: [TimeInterval]) {
        let generation = lifecycleGeneration
        let pid = app.processIdentifier
        let identity = processIdentity(pid: pid, bundleID: app.bundleIdentifier)
        for delay in delays {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.lifecycleGeneration == generation, !app.isTerminated,
                    self.processProvider.isAlive(pid: pid),
                    ScanAdmissionDecision.ProcessIdentity.matches(
                        probed: identity,
                        current: self.processIdentity(pid: pid, bundleID: app.bundleIdentifier)
                    )
                else { return }
                if self.apps[pid] != nil {
                    self.scheduleEventRead(pid: pid, source: .initialEnumeration)
                } else {
                    self.probeAdmissions([identity], source: .launchRetry)
                }
            }
        }
    }

    // MARK: - 일반 앱이 아닌 항목의 추적 해제

    /// 좌석이 없는 프로세스가 .regular를 벗어나면 빈 실행 카드 제거.
    /// 창 닫힘보다 활성화 정책 전환이 늦을 수 있어 재시도로 확인.
    private func scheduleNonRegularEviction(pid: pid_t) {
        nonRegularEvictionTasks[pid]?.cancel()
        let probedIdentity = processIdentity(pid: pid, bundleID: apps[pid]?.bundleIdentifier)
        nonRegularEvictionTasks[pid] = Task { @MainActor [weak self] in
            for delay in Self.nonRegularEvictionDelays {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard !Task.isCancelled, let self else { return }
                switch self.evictIfNonRegular(pid: pid, probedIdentity: probedIdentity) {
                case .keepRegular, .keepPolicyUnknown:
                    continue
                case .evict, .keepUntracked, .keepFinder, .keepHasSeats, .keepIdentityChanged:
                    self.nonRegularEvictionTasks.removeValue(forKey: pid)
                    return
                }
            }
            self?.nonRegularEvictionTasks.removeValue(forKey: pid)
        }
    }

    /// 좌석 없는 일반 앱이 활성화 정책을 벗어났는지 확인하여 조건부 제거.
    @discardableResult
    private func evictIfNonRegular(
        pid: pid_t,
        probedIdentity: ScanAdmissionDecision.ProcessIdentity? = nil
    ) -> NonRegularEvictionDecision.Verdict {
        let app = apps[pid]
        let currentIdentity = processIdentity(pid: pid, bundleID: app?.bundleIdentifier)
        let verdict = NonRegularEvictionDecision.verdict(
            isTracked: app != nil,
            isFinder: FinderWindowRules.isFinder(bundleIdentifier: app?.bundleIdentifier),
            hasSeats: !(app?.windowOrder.isEmpty ?? true),
            identityMatches: probedIdentity.map {
                ScanAdmissionDecision.ProcessIdentity.matches(probed: $0, current: currentIdentity)
            } ?? true,
            isRegular: app == nil ? nil : processProvider.isRegularApplication(pid: pid)
        )
        if verdict == .evict { evictNonRegularEntry(pid: pid) }
        return verdict
    }

    /// 일반 앱 정책을 벗어난 빈 항목의 구독·캐시를 정리하고 화면 갱신.
    private func evictNonRegularEntry(pid: pid_t) {
        nonRegularEvictionTasks.removeValue(forKey: pid)?.cancel()
        guard let app = apps[pid], app.windowOrder.isEmpty else { return }
        logger.info(
            "evict: pid=\(pid) \(app.appName, privacy: .public) left .regular with no seats, dropping the app-level fallback"
        )
        cgSnapshotCache.invalidate()
        discardEventReads(pid: pid)
        observers[pid]?.stop()
        observers.removeValue(forKey: pid)
        clearInventoryDiagnostics(pid: pid)
        gateStates.removeValue(forKey: pid)
        cancelAbsenceProbeTimer(pid: pid)
        scanMemos.removeValue(forKey: pid)
        scanDirtyPIDs.remove(pid)
        scanCandidateCache = nil
        apps.removeValue(forKey: pid)
        appOrder.removeAll { $0 == pid }
        elementCache.removeAll(pid: pid)
        rebuildSnapshot()
    }

    /// 좌석 해제 알림 없이 정책이 바뀐 빈 앱 항목 재확인.
    private func sweepNonRegularZeroSeatEntries() {
        for pid in appOrder where apps[pid]?.windowOrder.isEmpty == true {
            evictIfNonRegular(pid: pid)
        }
    }

    // MARK: - 앱 창 목록 조회

    /// 등록 앱의 창을 대조하고 좌석 변경 시에만 스냅샷 갱신.
    private func enumerateWindows(for pid: pid_t, source: InventoryReconcileSource) {
        guard apps[pid] != nil else { return }
        let cgSnapshot = cgSnapshotProvider()
        if readAndReconcileSynchronously(pid: pid, cgSnapshot: cgSnapshot, now: Date(), source: source) {
            rebuildSnapshot(after: cgSnapshot)
        }
    }

    /// 비동기 조회를 끈 진단 모드에서만 사용.
    private func readAndReconcileSynchronously(
        pid: pid_t,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        now: Date,
        source: InventoryReconcileSource
    ) -> Bool {
        guard let app = apps[pid] else { return false }
        let observation = prepareWindowRead(
            reader.windowReadResult(forPID: pid),
            application: eligibilityApplication(for: app),
            cgSnapshot: cgSnapshot
        )
        return reconcileSeats(
            pid: pid,
            cgSnapshot: cgSnapshot,
            now: now,
            source: source,
            eligible: observation.windows.eligible,
            axReadOutcome: observation.outcome,
            readMode: .untimed,
            usedPreloadedAX: false
        )
    }

    /// 성공한 빈 AX 목록과 조회 실패를 구분하고 같은 CG 촬영으로 합격 창을 선별.
    private func prepareWindowRead(
        _ result: AXWindowReadResult,
        application: AppTrackerWindowEligibility.Application,
        cgSnapshot: AppTrackerCGWindowSnapshot
    ) -> (windows: ScanAdmissionDecision.Prepared<AXWindowSnapshot>, outcome: InventoryAXReadOutcome) {
        let rawWindows: [AXWindowSnapshot]?
        let outcome: InventoryAXReadOutcome
        switch result {
        case .success(let windows):
            rawWindows = windows
            outcome = .success(count: windows.count)
        case .unread(let error):
            rawWindows = nil
            outcome = .unread(errorCode: error.rawValue)
        }
        let prepared = ScanAdmissionDecision.prepare(rawWindows: rawWindows) {
            isEligible($0, application: application, cgSnapshot: cgSnapshot)
        }
        return (prepared, outcome)
    }

    /// AX 창 속성과 같은 CG 촬영의 투명도·layer를 결합하여 등록 여부 판단.
    private func isEligible(
        _ snap: AXWindowSnapshot,
        application: AppTrackerWindowEligibility.Application,
        cgSnapshot: AppTrackerCGWindowSnapshot
    ) -> Bool {
        let alpha = snap.cgWindowID.flatMap { cgSnapshot.alphaByWindowID[$0] }
        return windowEligibility.isEligible(
            title: snap.title,
            role: snap.role,
            subrole: snap.subrole,
            bounds: snap.bounds,
            alpha: alpha,
            isMinimized: snap.isMinimized,
            isBelowNormalLayer: snap.cgWindowID.map {
                cgSnapshot.belowNormalLayerWindowIDs.contains($0)
            } ?? false,
            application: application
        )
    }

    private func eligibilityApplication(for app: AppEntry) -> AppTrackerWindowEligibility.Application {
        AppTrackerWindowEligibility.Application(
            bundleIdentifier: app.bundleIdentifier,
            appName: app.appName,
            activationPolicy: app.activationPolicy,
            executablePath: app.executablePath
        )
    }

    private func eligibilityApplication(for app: NSRunningApplication) -> AppTrackerWindowEligibility.Application {
        return AppTrackerWindowEligibility.Application(
            bundleIdentifier: app.bundleIdentifier,
            appName: app.localizedName ?? app.bundleIdentifier ?? "\(app.processIdentifier)",
            activationPolicy: app.activationPolicy,
            executablePath: app.executableURL?.path
        )
    }

    // MARK: - 창별 AX 알림 구독

    /// AX 요소가 있는 모든 좌석 배치에서 창 알림 구독. 생성·탭 교체·분리·유지 경로에 공통 적용.
    /// 초기·갱신 시도는 즉시 처리하고 재시도는 메인 처리 회차 끝에 최대 하나 실행.
    private func subscribeWindow(
        pid: pid_t,
        element: AXUIElement,
        cgWindowID: CGWindowID,
        context: InventoryReconcileContext?
    ) {
        guard let observer = observers[pid] else { return }
        switch observer.registerWindow(element, cgWindowID: cgWindowID) {
        case .none:
            return
        case .attempted(let report):
            recordSubscriptionAttempt(report, context: context, flushID: nil)
        case .retryDue(let candidate):
            retryCandidates.append(candidate)
            guard !retryFlushScheduled else { return }
            retryFlushScheduled = true
            // 이벤트·일괄 조회·검색·초기 등록의 전체 결과 반영 후 함께 도착한 PID의 재시도 후보 선택.
            let generation = lifecycleGeneration
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.flushRetryCandidates()
                }
            }
        }
    }

    /// 현재 처리 회차의 유효한 구독 재시도 후보 중 하나만 실행.
    private func flushRetryCandidates() {
        retryFlushScheduled = false
        let candidates = retryCandidates
        retryCandidates.removeAll()
        guard !candidates.isEmpty else { return }
        nextRetryFlushID &+= 1
        let flushID = nextRetryFlushID
        let observers = self.observers
        let choice = WindowSubscriptionRetryScheduler.pick(candidates) { candidate in
            observers[candidate.pid]?.isRetryValid(candidate) ?? false
        }
        let report = choice.picked.flatMap { observers[$0.pid]?.performRetry($0) }
        guard inventoryLog.isEnabled else { return }
        inventoryLog.record(
            .subscriptionRetryFlush(
                InventorySubscriptionRetryFlushPayload(
                    flushID: flushID,
                    candidates: candidates.map {
                        InventorySubscriptionRetryCandidateEntry(pid: $0.pid, cgWindowID: $0.cgWindowID)
                    },
                    skippedInvalid: choice.skippedInvalid,
                    executedPID: report?.pid,
                    executedCgWindowID: report?.cgWindowID,
                    durationMs: report?.durationMs
                )
            )
        )
        if let report { recordSubscriptionAttempt(report, context: nil, flushID: flushID) }
    }

    /// 알림별 원시 응답과 시간 예산 결과를 구독 진단에 기록.
    private func recordSubscriptionAttempt(
        _ report: WindowSubscriptionAttemptReport,
        context: InventoryReconcileContext?,
        flushID: UInt64?
    ) {
        guard inventoryLog.isEnabled else { return }
        recordSubscriptionEvent(
            InventoryWindowSubscriptionPayload(
                event: .attempt,
                context: context,
                flushID: flushID,
                pid: report.pid,
                bundleID: apps[report.pid]?.bundleIdentifier,
                cgWindowID: report.cgWindowID,
                instanceID: report.instanceID,
                previousInstanceID: report.previousInstanceID,
                kind: report.kind,
                results: Dictionary(uniqueKeysWithValues: report.results.map { ($0.key.logName, $0.value.rawValue) }),
                stop: report.stop,
                covered: report.covered,
                durationMs: (report.durationMs * 10).rounded() / 10
            )
        )
    }

    /// 파괴 알림이 현재 구독을 제거했는지 진단 기록.
    private func noteSubscriptionDestroyNotified(pid: pid_t, cgWindowID: CGWindowID, removedInstanceID: UInt64?) {
        guard inventoryLog.isEnabled else { return }
        recordSubscriptionEvent(
            InventoryWindowSubscriptionPayload(
                event: .destroyNotified,
                context: nil,
                flushID: nil,
                pid: pid,
                bundleID: apps[pid]?.bundleIdentifier,
                cgWindowID: cgWindowID,
                instanceID: removedInstanceID,
                removedCurrent: removedInstanceID != nil
            )
        )
    }

    private func recordSubscriptionEvent(_ payload: InventoryWindowSubscriptionPayload) {
        inventoryLog.record(.windowSubscription(payload))
    }

    // MARK: - AX 창 이벤트 처리

    /// 새 창 알림으로 조회 상태를 무효화하고 제한 시간 창 조회 예약.
    private func handleWindowCreated(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        scheduleEventRead(pid: pid, source: .windowCreated)
    }

    /// 파괴된 ID의 이력·요소 캐시를 제거하고 후속 창 대조 예약.
    private func handleWindowDestroyed(pid: pid_t, cgWindowID: CGWindowID) {
        guard apps[pid] != nil else { return }
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        invalidateEventReads(pid: pid)
        destroyedCGIDs[cgWindowID] = Date()
        purgeFromSeatHistories(cgWindowID)
        // 파괴 알림이 CG 목록 갱신보다 먼저 올 수 있어 AX 요소 캐시는 즉시 제거.
        elementCache.remove(pid: pid, cgWindowID: cgWindowID)
        // 현재 탭만 닫힌 경우 같은 좌석의 token을 유지해야 하므로 좌석 삭제는 후속 대조에서 결정.
        // 닫힌 앱의 무제한 AX 조회가 메인 스레드를 막지 않도록 제한 시간 백그라운드 조회 사용.
        scheduleEventRead(pid: pid, source: .windowDestroyed)
    }

    /// 최소화를 즉시 반영하고 진행 중 조회의 낡은 상태 적용 차단.
    private func handleWindowMinimized(pid: pid_t, cgWindowID: CGWindowID) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        invalidateEventReads(pid: pid)
        apps[pid]?.windowsByID[cgWindowID]?.isMinimized = true
        apps[pid]?.windowsByID[cgWindowID]?.isFocused = false
        rebuildSnapshot()
    }

    /// 복원을 즉시 반영하고 진행 중 조회의 낡은 상태 적용 차단.
    private func handleWindowDeminiaturized(pid: pid_t, cgWindowID: CGWindowID) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        invalidateEventReads(pid: pid)
        apps[pid]?.windowsByID[cgWindowID]?.isMinimized = false
        rebuildSnapshot()
    }

    /// 초점 변경을 후속 창 조회에 반영.
    private func handleFocusedWindowChanged(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        scheduleEventRead(pid: pid, source: .focusChanged)
    }

    /// 제목 변경을 후속 창 조회에 반영.
    private func handleTitleChanged(pid: pid_t, cgWindowID: CGWindowID) {
        markReconcileGateDirty(pid: pid)
        scheduleEventRead(pid: pid, source: .titleChanged)
    }

    /// 이벤트 발생 PID의 조회 생략 상태와 전역 CG 재사용 세대 무효화.
    private func markReconcileGateDirty(pid: pid_t) {
        gateStates[pid]?.dirty = true
        cgSnapshotCache.invalidate()
    }

    /// 변경 세대를 올리고 진행 중 조회를 대체할 후속 요청 유지.
    private func invalidateEventReads(pid: pid_t) {
        guard apps[pid] != nil else { return }
        mutationGenerations[pid, default: 0] &+= 1
        // 진행 중 조회는 변경 세대가 달라져 폐기되므로 최신 출처로 후속 조회 보장.
        // 파괴·최소화가 연속 도착해도 3초 tombstone이 끝나기 전에 닫힌 좌석을 재확인.
        if let inFlight = pendingEventReads[pid], trailingEventSources[pid] == nil {
            trailingEventSources[pid] = inFlight.source
        }
    }

    /// 종료·추적 해제 시 PID 상태 제거. 늦은 응답은 단조 증가 요청 token 불일치로 폐기.
    private func discardEventReads(pid: pid_t) {
        pendingEventReads.removeValue(forKey: pid)
        trailingEventSources.removeValue(forKey: pid)
        mutationGenerations.removeValue(forKey: pid)
    }

    /// PID별 조회를 하나로 병합하고 AX·누락 확인·CG 촬영을 백그라운드에서 실행.
    private func scheduleEventRead(pid: pid_t, source: InventoryReconcileSource) {
        guard apps[pid] != nil else { return }
        guard eventAXAsyncEnabled || source == .initialEnumeration else {
            enumerateWindows(for: pid, source: source)
            return
        }
        if pendingEventReads[pid] != nil {
            // 진행 중 조회가 있으면 최신 이벤트 출처 하나만 보관. 완료 후 소비하고 다음 조회 시작.
            trailingEventSources[pid] = source
            return
        }

        nextEventReadToken &+= 1
        let request = PendingEventRead(
            token: nextEventReadToken,
            mutationGeneration: mutationGenerations[pid, default: 0],
            identity: processIdentity(pid: pid, bundleID: apps[pid]?.bundleIdentifier),
            source: source,
            absenceProbes: takeDueAbsenceProbes(pid: pid)
        )
        pendingEventReads[pid] = request
        let reader = self.reader
        let cgSnapshotProvider = self.cgSnapshotProvider
        let probeProvider = self.onScreenWindowIDsProvider
        let prober = self.absentSeatProber
        let app = apps[pid]
        let ticket = cgSnapshotCache.ticket(
            at: uptimeProvider(),
            requiresAbsenceProbe: !request.absenceProbes.isEmpty,
            hasAbsenceClock: app?.windowOrder.contains { app?.windowsByID[$0]?.minAbsentSince != nil } ?? false,
            hasPhantomCandidate: app?.windowOrder.contains { app?.windowsByID[$0]?.everSeenVisible == false } ?? false,
            observerActive: observerActive(pid: pid)
        )

        Task.detached { [weak self] in
            let result = reader.inventoryWindows(forPID: pid, messagingTimeout: 0.1)
            // AX 목록 조회 성공 시에만 누락 확인 수행. 이후 CG를 촬영하여 그 사이 다시 표시된 창을 보호.
            var evidence: [AbsentSeatProbeEvidence] = []
            if !request.absenceProbes.isEmpty, case .success = result {
                evidence = request.absenceProbes.map { prober.probe($0, messagingTimeout: 0.1) }
            }
            let acquisition = ticket.acquire(
                axWindowIDs: Set(result.windowsOrEmpty.compactMap(\.cgWindowID)),
                probe: probeProvider,
                capture: cgSnapshotProvider
            )
            let landedEvidence = evidence
            await MainActor.run { [weak self] in
                guard let self, self.pendingEventReads[pid]?.token == request.token else { return }
                self.cgSnapshotCache.store(acquisition)
                self.completeEventRead(
                    pid: pid,
                    request: request,
                    result: result,
                    cgSnapshot: acquisition.snapshot,
                    absenceEvidence: landedEvidence
                )
            }
        }
    }

    private enum EventReadLanding {
        case staleToken  // 대체된 요청은 폐기. 후속 요청은 새 조회가 처리.
        case skipped  // token은 소비했으나 변경 세대·프로세스 신원이 달라 상태 반영 생략.
        case reconciled(seatsChanged: Bool)
    }

    /// 대기 token을 검증·소비하고 변경 세대와 프로세스 신원을 확인한 뒤 좌석 대조.
    /// 스냅샷 재생성과 후속 조회는 호출자가 처리하여 일괄 조회는 최대 한 번만 게시.
    private func landEventRead(
        pid: pid_t,
        request: PendingEventRead,
        result: AXWindowReadResult,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        absenceEvidence: [AbsentSeatProbeEvidence] = []
    ) -> EventReadLanding {
        guard pendingEventReads[pid]?.token == request.token else { return .staleToken }
        pendingEventReads.removeValue(forKey: pid)

        let currentIdentity = apps[pid].map {
            processIdentity(pid: pid, bundleID: $0.bundleIdentifier)
        }
        guard mutationGenerations[pid, default: 0] == request.mutationGeneration,
            currentIdentity.map({
                ScanAdmissionDecision.ProcessIdentity.matches(probed: request.identity, current: $0)
            }) == true,
            let app = apps[pid]
        else { return .skipped }

        let observation = prepareWindowRead(
            result,
            application: eligibilityApplication(for: app),
            cgSnapshot: cgSnapshot
        )
        let rawAXCgIDs = result.isSuccess ? Set(result.windowsOrEmpty.compactMap(\.cgWindowID)) : nil
        var evidenceByCgID: [CGWindowID: AbsentSeatProbeEvidence] = [:]
        for item in absenceEvidence { evidenceByCgID[item.request.cgWindowID] = item }
        let seatsChanged = reconcileSeats(
            pid: pid,
            cgSnapshot: cgSnapshot,
            now: Date(),
            source: request.source,
            eligible: observation.windows.eligible,
            axReadOutcome: observation.outcome,
            readMode: .timed,
            rawAXCgIDs: rawAXCgIDs,
            absenceEvidence: evidenceByCgID
        )
        return .reconciled(seatsChanged: seatsChanged)
    }

    /// 유효한 이벤트 조회를 반영하고 화면 표시 변화와 후속 조회 처리.
    private func completeEventRead(
        pid: pid_t,
        request: PendingEventRead,
        result: AXWindowReadResult,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        absenceEvidence: [AbsentSeatProbeEvidence] = []
    ) {
        let landing = landEventRead(
            pid: pid,
            request: request,
            result: result,
            cgSnapshot: cgSnapshot,
            absenceEvidence: absenceEvidence
        )
        if case .reconciled = landing {
        } else {
            for item in absenceEvidence {
                recordAbsenceProbe(
                    evidence: item,
                    verdict: nil,
                    discardReason: {
                        if case .staleToken = landing { return "staleToken" }
                        return "skipped"
                    }(),
                    pid: pid,
                    bundleID: apps[pid]?.bundleIdentifier,
                    context: nil,
                    firstHiddenAgeMs: nil
                )
            }
        }
        switch landing {
        case .staleToken:
            return
        case .skipped:
            break
        case .reconciled(let seatsChanged):
            let onScreenChanged =
                request.source == .frontmostPoll && !cgSnapshot.captureFailed
                && cgSnapshot.onScreenWindowIDs != lastOnScreenCGIDs
            if seatsChanged || onScreenChanged {
                rebuildSnapshot(after: cgSnapshot)
            }
        }
        consumeTrailingEventRead(pid: pid)
        armAbsenceProbes(pid: pid)
    }

    /// 진행 중 도착한 최신 이벤트를 한 번 소비하여 다음 조회 예약.
    private func consumeTrailingEventRead(pid: pid_t) {
        if let trailingSource = trailingEventSources.removeValue(forKey: pid), apps[pid] != nil {
            scheduleEventRead(pid: pid, source: trailingSource)
        }
    }

    // MARK: - 창 목록의 주기적 재확인

    /// 5초 주기 대조를 현재 추적 세대에 연결.
    private func startReconcileTimer() {
        let generation = lifecycleGeneration
        reconcileTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.reconcile()
            }
        }
        reconcileTimer?.tolerance = 0.5
    }

    // AX 알림이 없는 탭 전환을 감지하도록 전면 앱을 0.5초마다 조회.
    // CG 화면 표시 집합 변화와 AX 제목·초점 반영. 추적하지 않는 전면 앱이면 생략.
    // 조용한 회차에는 CG 전체 표만 재사용하고 AX는 계속 조회.
    private func startFrontmostPollTimer() {
        let generation = lifecycleGeneration
        frontmostPollTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                self.pollFrontmostApp()
            }
        }
        frontmostPollTimer?.tolerance = 0.05
    }

    /// 설정에 따라 전면 PID 캐시를 사용하거나 실제 값 조회.
    private func currentFrontmostPID() -> pid_t? {
        guard frontmostCacheEnabled else {
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        if let cached = cachedFrontmostPID { return cached }
        let live = NSWorkspace.shared.frontmostApplication?.processIdentifier
        cachedFrontmostPID = live
        return live
    }

    /// 5초마다 실제 전면 PID를 조회하여 캐시 보정. 일시적으로 nil이면 이전 값 유지.
    private func refreshFrontmostCache() {
        guard frontmostCacheEnabled else { return }
        if let live = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            cachedFrontmostPID = live
        }
    }

    /// 권한이 있고 추적 중인 전면 앱만 빠른 조회 대상으로 선택.
    private func pollFrontmostApp() {
        guard AXIsProcessTrusted() else { return }
        guard let pid = currentFrontmostPID(), apps[pid] != nil else { return }

        scheduleFrontmostPoll(pid: pid)
    }

    /// 전면 앱 상태를 제한 시간 백그라운드 경로 또는 기존 동기 경로로 조회.
    private func scheduleFrontmostPoll(pid: pid_t) {
        guard apps[pid] != nil else { return }

        // 0.5초 주기는 유지하되 전체 AXWindows 조회는 백그라운드에서 수행하여 UI 지연 방지.
        if eventAXAsyncEnabled {
            scheduleEventRead(pid: pid, source: .frontmostPoll)
            return
        }

        // 전면 앱을 0.5초마다 대조하여 AX 알림 누락 시에도 활성 탭·최소화·분리 상태 반영.
        let cgSnapshot = cgSnapshotProvider()
        var changed = readAndReconcileSynchronously(
            pid: pid,
            cgSnapshot: cgSnapshot,
            now: Date(),
            source: .frontmostPoll
        )
        // 좌석 서명이 같아도 화면 표시 집합이 바뀌면 활성 탭을 반영하도록 스냅샷 갱신.
        if !cgSnapshot.captureFailed, cgSnapshot.onScreenWindowIDs != lastOnScreenCGIDs { changed = true }
        if changed { rebuildSnapshot(after: cgSnapshot) }
    }

    /// 종료된 앱과 화면 귀속을 정리하고 주기 창 조회·후보 검색 실행.
    private func reconcile() {
        guard AXIsProcessTrusted() else { return }
        purgeStaleTombstones()
        refreshFrontmostCache()
        let now = Date()
        var changed = false

        // 호스트와 창 소유 PID가 다른 앱의 종료 알림 누락에 대비해 사라진 프로세스 정리.
        var deadPIDs: [pid_t] = []
        for pid in appOrder {
            if !processProvider.isAlive(pid: pid) {
                // Finder는 종료·재시작 사이에도 빈 앱 항목 유지.
                if FinderWindowRules.isFinder(bundleIdentifier: apps[pid]?.bundleIdentifier) { continue }
                deadPIDs.append(pid)
                logger.info("reconcile: pid=\(pid) no longer exists (POSIX kill(0) == ESRCH), removing stale entry")
            }
        }
        for pid in deadPIDs {
            // 앱 삭제 전 좌석별 processGone 기록. 새 AX·CG 관측이 없으므로 기존 메모리 상태만 기록.
            // 관측하지 않은 필드를 0·false로 대체하지 않고 pid와 seatToken으로 식별.
            if let app = apps[pid] { recordProcessGoneSeats(app: app) }
            observers[pid]?.stop()
            observers.removeValue(forKey: pid)
            apps.removeValue(forKey: pid)
            appOrder.removeAll { $0 == pid }
            clearInventoryDiagnostics(pid: pid)
            gateStates.removeValue(forKey: pid)
            cancelAbsenceProbeTimer(pid: pid)
            discardEventReads(pid: pid)
            elementCache.removeAll(pid: pid)
            changed = true
        }

        // 전체 대조 회차가 같은 CG 창 스냅샷을 공유.
        let cgSnapshot = cgSnapshotProvider()
        // AX 조회를 생략한 PID까지 포함하여 모든 가시 좌석의 화면 귀속 갱신.
        if !cgSnapshot.captureFailed {
            updateOnScreenWindowIDs(cgSnapshot.onScreenWindowIDs)
            if refreshDisplayAttributionFromCG(cgSnapshot) { changed = true }
        }

        if let timeout = periodicReconcileTimeout, eventAXAsyncEnabled {
            // 종료된 프로세스는 백그라운드 일괄 조회를 기다리지 않고 즉시 화면에서 제거.
            if changed { rebuildSnapshot(after: cgSnapshot) }
            // 누락 확인은 단일 PID 조회로 보내고 진행 중인 해당 PID는 일괄 조회에서 제외.
            for pid in appOrder where pendingEventReads[pid] == nil && hasDueAbsenceProbe(pid: pid) {
                scheduleEventRead(pid: pid, source: .absenceProbe)
            }
            schedulePeriodicBatchRead(cgSnapshot: cgSnapshot, timeout: timeout)
        } else {
            // DOCK_RECONCILE_AX_TIMEOUT_MS=0 또는 DOCK_EVENT_AX_ASYNC=0이면 기존 메인 스레드 무제한 조회.
            for pid in appOrder {
                if readAndReconcileSynchronously(pid: pid, cgSnapshot: cgSnapshot, now: now, source: .periodicReconcile)
                {
                    changed = true
                }
            }
            if changed { rebuildSnapshot(after: cgSnapshot) }
        }
        scanNonAdmittedApps(cgSnapshot: cgSnapshot)
    }

    /// 진행 중 PID를 제외한 창을 단일 백그라운드 작업에서 순차 제한 시간 조회. 결과는 한 번에 반영.
    /// PID마다 pending token 하나를 유지하여 중복 일괄 조회를 차단하고 도중 이벤트는 후속 조회로 병합.
    private func schedulePeriodicBatchRead(cgSnapshot: AppTrackerCGWindowSnapshot, timeout: TimeInterval) {
        var batch: [(pid: pid_t, request: PendingEventRead)] = []
        for pid in appOrder {
            guard pendingEventReads[pid] == nil, let app = apps[pid] else { continue }
            if reconcileSkipEnabled, shouldSkipPeriodicRead(pid: pid, app: app, cgSnapshot: cgSnapshot) {
                continue
            }
            nextEventReadToken &+= 1
            let request = PendingEventRead(
                token: nextEventReadToken,
                mutationGeneration: mutationGenerations[pid, default: 0],
                identity: processIdentity(pid: pid, bundleID: app.bundleIdentifier),
                source: .periodicReconcile
            )
            pendingEventReads[pid] = request
            batch.append((pid, request))
        }
        guard !batch.isEmpty else { return }
        let reader = self.reader

        Task.detached { [weak self] in
            var results: [(pid: pid_t, request: PendingEventRead, result: AXWindowReadResult)] = []
            for entry in batch {
                results.append(
                    (
                        entry.pid,
                        entry.request,
                        reader.inventoryWindows(forPID: entry.pid, messagingTimeout: timeout)
                    )
                )
            }
            let landed = results
            await MainActor.run { [weak self] in
                self?.completePeriodicBatch(landed, cgSnapshot: cgSnapshot)
            }
        }
    }

    /// PeriodicReconcileSkipDecision의 모든 조건을 충족할 때만 해당 PID의 AX 조회 생략.
    /// 생략한 회차에는 unread와 동일하게 관측 상태를 진행하지 않음.
    private func shouldSkipPeriodicRead(
        pid: pid_t,
        app: AppEntry,
        cgSnapshot: AppTrackerCGWindowSnapshot
    ) -> Bool {
        let gate = gateStates[pid]
        let input = PeriodicReconcileSkipDecision.Input(
            captureFailed: cgSnapshot.captureFailed,
            currentCGIDs: cgSnapshot.windowIDsByPID[pid] ?? [],
            lastObservedCGIDs: gate?.lastCGIDs,
            dirtySinceLastRead: gate?.dirty ?? true,
            hasAbsenceClock: app.windowOrder.contains { app.windowsByID[$0]?.minAbsentSince != nil },
            hasPhantomCandidate: app.windowOrder.contains { app.windowsByID[$0]?.everSeenVisible == false },
            lastReadWasUnread: gate?.lastReadWasUnread ?? true,
            lastRoundChanged: gate?.lastRoundChanged ?? true,
            observerActive: observerActive(pid: pid),
            allSeatsSubscribed: allSeatsSubscribed(pid: pid, app: app),
            uptimeSinceLastFullRead: gate.map { uptimeProvider() - $0.lastFullReadUptime } ?? .infinity,
            seatOnScreenChanged: absentSeatReleaseEnabled
                && gate.map {
                    $0.lastSeatOnScreenIDs != Set(app.windowOrder).intersection(cgSnapshot.onScreenWindowIDs)
                } ?? false
        )
        return PeriodicReconcileSkipDecision.verdict(input) == .skip
    }

    /// 주기 조회 생략 전 모든 좌석의 AX 알림 구독 확인. 관측기가 없는 경우는 별도 관측기 조건에서 차단.
    private func allSeatsSubscribed(pid: pid_t, app: AppEntry) -> Bool {
        guard let observer = observers[pid], observer.isActive else { return true }
        return app.windowOrder.allSatisfy { observer.isCovered(cgWindowID: $0) }
    }

    private func observerActive(pid: pid_t) -> Bool {
        #if DEBUG
        if let override = observerActiveOverridesForTesting[pid] { return override }
        #endif
        return observers[pid]?.isActive ?? false
    }

    /// 유효한 PID별 조회를 모아 최대 한 번 게시하고 후속 이벤트 처리.
    private func completePeriodicBatch(
        _ results: [(pid: pid_t, request: PendingEventRead, result: AXWindowReadResult)],
        cgSnapshot: AppTrackerCGWindowSnapshot
    ) {
        var changed = false
        var landedPIDs: [pid_t] = []
        for entry in results {
            switch landEventRead(pid: entry.pid, request: entry.request, result: entry.result, cgSnapshot: cgSnapshot) {
            case .staleToken:
                continue
            case .skipped:
                landedPIDs.append(entry.pid)
            case .reconciled(let seatsChanged):
                if seatsChanged { changed = true }
                landedPIDs.append(entry.pid)
            }
        }
        if changed { rebuildSnapshot(after: cgSnapshot) }
        for pid in landedPIDs {
            consumeTrailingEventRead(pid: pid)
            armAbsenceProbes(pid: pid)
        }
    }

    /// 주기 CG 스냅샷이 있으면 탐색 생략 조건과 등록에 재사용.
    /// 초기 보충 검색처럼 nil이면 조건·메모리를 우회하여 검색하고 등록 시 새로 촬영.
    private func scanNonAdmittedApps(cgSnapshot: AppTrackerCGWindowSnapshot? = nil) {
        guard !isScanningCandidates else { return }
        var slowFullScanDue = false
        if cgSnapshot != nil, scanGateEnabled {
            let uptime = uptimeProvider()
            slowFullScanDue =
                lastFullScanUptime.map {
                    uptime - $0 >= ScanProbeGateDecision.defaultFullScanInterval
                } ?? true
            if slowFullScanDue {
                lastFullScanUptime = uptime
                // 좌석 해제 없이 .regular를 벗어난 프로세스도 잡도록 좌석 없는 항목을 60초마다 확인.
                sweepNonRegularZeroSeatEntries()
            }
        }
        // 백그라운드 조회 중 PID가 재사용될 수 있어 탐색 당시 프로세스 세대도 함께 보관.
        let candidates: [ScanAdmissionDecision.ProcessIdentity]
        if let cgSnapshot, scanGateEnabled {
            // 후보 캐시는 무효화되거나 전체 검색 기한이 될 때 재구성. 이미 등록되거나 종료된 PID는 매번 제외.
            if scanCandidateCache == nil || slowFullScanDue {
                scanCandidateCache = enumerateScanCandidates()
            }
            candidates = (scanCandidateCache ?? []).compactMap { entry in
                guard apps[entry.pid] == nil, processProvider.isAlive(pid: entry.pid) else { return nil }
                let identity = processIdentity(pid: entry.pid, bundleID: entry.bundleID)
                let verdict = ScanProbeGateDecision.verdict(
                    .init(
                        captureFailed: cgSnapshot.captureFailed,
                        cgWindowIDs: cgSnapshot.windowIDsByPID[entry.pid] ?? [],
                        memo: scanMemos[entry.pid],
                        currentIdentity: identity,
                        workspaceDirty: scanDirtyPIDs.contains(entry.pid),
                        slowFullScanDue: slowFullScanDue
                    )
                )
                guard case .probe = verdict else { return nil }
                scanDirtyPIDs.remove(entry.pid)
                return identity
            }
        } else {
            // 초기 보충 검색 또는 DOCK_SCAN_GATE=0이면 현재 실행 앱 전체 열거.
            candidates = runningApplications.compactMap { app in
                let pid = app.processIdentifier
                guard isRegularNonSelf(app), !app.isTerminated, apps[pid] == nil else { return nil }
                scanDirtyPIDs.remove(pid)
                return processIdentity(pid: pid, bundleID: app.bundleIdentifier)
            }
        }
        guard !candidates.isEmpty else { return }

        isScanningCandidates = true
        probeAdmissions(candidates, source: .scan, tickSnapshot: cgSnapshot)
    }

    /// NSWorkspace 앱 속성을 동기 조회하므로 후보 캐시가 무효이거나 주기적 전체 조회가 필요할 때만 호출.
    private func enumerateScanCandidates() -> [(pid: pid_t, bundleID: String?)] {
        runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard isRegularNonSelf(app), !app.isTerminated, apps[pid] == nil else { return nil }
            return (pid, app.bundleIdentifier)
        }
    }

    /// AX 조회를 메인 스레드 밖에서 한 번 수행하고, 프로세스 세대를 확인한 뒤 같은 결과로 등록.
    private func probeAdmissions(
        _ candidates: [ScanAdmissionDecision.ProcessIdentity],
        source: InventoryAdmissionProbeSource,
        messagingTimeout: TimeInterval? = 0.1,
        tickSnapshot: AppTrackerCGWindowSnapshot? = nil
    ) {
        let generation = lifecycleGeneration
        let reader = self.reader
        let cgSnapshotProvider = self.cgSnapshotProvider
        Task.detached { [weak self] in
            let start = DispatchTime.now().uptimeNanoseconds
            let results = candidates.map { identity in
                let result =
                    messagingTimeout.map { reader.inventoryWindows(forPID: identity.pid, messagingTimeout: $0) }
                    ?? reader.windowReadResult(forPID: identity.pid)
                return (identity, result)
            }
            let elapsed = TimeInterval(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000_000
            let snapshot = elapsed <= 1.0 ? tickSnapshot ?? cgSnapshotProvider() : cgSnapshotProvider()
            await MainActor.run { [weak self] in
                guard let self, self.lifecycleGeneration == generation else { return }
                if source != .launchRetry { self.isScanningCandidates = false }
                self.applyAdmissions(
                    results,
                    source: source,
                    messagingTimeout: messagingTimeout,
                    cgSnapshot: snapshot,
                    probeStart: start
                )
            }
        }
    }

    private func applyAdmissions(
        _ probed: [(identity: ScanAdmissionDecision.ProcessIdentity, result: AXWindowReadResult)],
        source: InventoryAdmissionProbeSource,
        messagingTimeout: TimeInterval?,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        probeStart: UInt64
    ) {
        var admitted = 0
        var unreadSeeds: [String] = []

        for entry in probed {
            let pid = entry.identity.pid
            guard processProvider.isAlive(pid: pid), let app = runningApplication(pid: pid) else {
                scanMemos.removeValue(forKey: pid)
                noteAdmissionVerdict(pid: pid, verdict: "skipProcessUnavailable", source: source.rawValue)
                recordAdmissionProbe(
                    source: source,
                    identity: entry.identity,
                    readMode: messagingTimeout == nil ? .untimed : .timed,
                    messagingTimeoutMs: messagingTimeout.map { Int(($0 * 1_000).rounded()) },
                    maxAttempts: messagingTimeout == nil ? 2 : 1,
                    result: entry.result,
                    eligibleWindowCount: nil,
                    verdict: .skipProcessUnavailable
                )
                continue
            }
            let bundleID = app.bundleIdentifier
            if source == .seed && !entry.result.isSuccess {
                unreadSeeds.append(app.localizedName ?? bundleID ?? "\(pid)")
            }
            let (prepared, readOutcome) = prepareWindowRead(
                entry.result,
                application: eligibilityApplication(for: app),
                cgSnapshot: cgSnapshot
            )
            let verdict = ScanAdmissionDecision.verdict(
                prepared,
                probedIdentity: entry.identity,
                currentIdentity: processIdentity(pid: pid, bundleID: bundleID),
                isRegularNonSelf: isRegularNonSelf(app),
                isTerminated: app.isTerminated,
                alreadyTracked: apps[pid] != nil
            )
            let keepFinder =
                source == .seed && FinderWindowRules.isFinder(bundleIdentifier: bundleID)
                && [.admit, .skipUnread, .skipNoEligible].contains(verdict)
            let admissionVerdict = keepFinder ? .admitFinderPersistent : inventoryAdmissionVerdict(verdict)
            noteAdmissionVerdict(pid: pid, verdict: admissionVerdict.rawValue, source: source.rawValue)
            recordAdmissionProbe(
                source: source,
                identity: entry.identity,
                readMode: messagingTimeout == nil ? .untimed : .timed,
                messagingTimeoutMs: messagingTimeout.map { Int(($0 * 1_000).rounded()) },
                maxAttempts: messagingTimeout == nil ? 2 : 1,
                result: entry.result,
                eligibleWindowCount: prepared.readFailed ? nil : prepared.eligible.count,
                verdict: admissionVerdict
            )
            // 합격 창이 없다는 확정 결과만 기억. unread는 기억하지 않아 5초 재시도 유지.
            if source == .scan && verdict == .skipNoEligible && !cgSnapshot.captureFailed {
                scanMemos[pid] = ScanProbeGateDecision.Memo(
                    identity: entry.identity,
                    lastCGIDs: cgSnapshot.windowIDsByPID[pid] ?? [],
                    verdictWasNoEligible: true
                )
            } else if source == .scan {
                scanMemos.removeValue(forKey: pid)
            }
            guard verdict == .admit || keepFinder else { continue }
            addApp(app)
            reconcileSeats(
                pid: pid,
                cgSnapshot: cgSnapshot,
                now: Date(),
                source: source == .seed ? .seed : .initialEnumeration,
                eligible: prepared.eligible,
                axReadOutcome: readOutcome,
                readMode: messagingTimeout == nil ? .untimed : .timed
            )
            if source != .seed {
                logger.info("\(source.rawValue): admitted pid=\(pid) (\(app.localizedName ?? bundleID ?? "?"))")
            }
            admitted += 1
        }

        if admitted > 0 { rebuildSnapshot(after: cgSnapshot) }
        if source == .seed {
            let elapsed = TimeInterval(DispatchTime.now().uptimeNanoseconds - probeStart) / 1_000_000_000
            logger.info(
                "seed done: \(admitted) admitted, \(unreadSeeds.count) unread [\(unreadSeeds.joined(separator: ", "))], elapsed=\(String(format: "%.2f", elapsed))s"
            )
        }
    }

    private func processIdentity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity {
        processProvider.identity(pid: pid, bundleID: bundleID)
    }

    /// 등록 탐색의 조회 결과와 합격 판정을 세션 로그에 기록.
    private func recordAdmissionProbe(
        source: InventoryAdmissionProbeSource,
        identity: ScanAdmissionDecision.ProcessIdentity,
        readMode: InventoryAdmissionReadMode,
        messagingTimeoutMs: Int?,
        maxAttempts: Int,
        result: AXWindowReadResult,
        eligibleWindowCount: Int?,
        verdict: InventoryAdmissionProbeVerdict
    ) {
        guard inventoryLog.isEnabled else { return }
        let readResult: InventoryAdmissionProbeReadResult
        let errorCode: Int32?
        let rawWindowCount: Int?
        switch result {
        case .success(let windows):
            readResult = .success
            errorCode = nil
            rawWindowCount = windows.count
        case .unread(let error):
            readResult = .unread
            errorCode = error.rawValue
            rawWindowCount = nil
        }
        inventoryLog.record(
            .admissionProbe(
                InventoryAdmissionProbePayload(
                    source: source,
                    pid: identity.pid,
                    bundleID: identity.bundleID,
                    processStartTimeSec: identity.startTimeSec,
                    processStartTimeUsec: identity.startTimeUsec,
                    readMode: readMode,
                    messagingTimeoutMs: messagingTimeoutMs,
                    maxAttempts: maxAttempts,
                    readResult: readResult,
                    errorCode: errorCode,
                    rawWindowCount: rawWindowCount,
                    eligibleWindowCount: eligibleWindowCount,
                    verdict: verdict
                )
            )
        )
    }

    /// 등록 정책 판정을 기존 진단 스키마 값으로 변환.
    private func inventoryAdmissionVerdict(
        _ verdict: ScanAdmissionDecision.Verdict
    ) -> InventoryAdmissionProbeVerdict {
        switch verdict {
        case .admit: return .admit
        case .skipNotRegular: return .skipNotRegular
        case .skipTerminated: return .skipTerminated
        case .skipAlreadyTracked: return .skipAlreadyTracked
        case .skipIdentityMismatch: return .skipIdentityMismatch
        case .skipUnread: return .skipUnread
        case .skipNoEligible: return .skipNoEligible
        }
    }

    // MARK: - 작업표시줄 스냅샷 생성

    /// CG 화면 표시 집합이 달라진 경우에만 가시성 변경 알림 전송.
    private func updateOnScreenWindowIDs(_ current: Set<CGWindowID>) {
        let previous = lastOnScreenCGIDs
        guard previous != current else { return }
        lastOnScreenCGIDs = current
        for record in snapshot.windows.values {
            guard let id = record.cgWindowID, previous.contains(id) != current.contains(id) else { continue }
            trackedWindowVisibilityDidChange.send()
            return
        }
    }

    private func rebuildSnapshot(after cgSnapshot: AppTrackerCGWindowSnapshot) {
        rebuildSnapshot(onScreenCGIDs: cgSnapshot.captureFailed ? lastOnScreenCGIDs : cgSnapshot.onScreenWindowIDs)
    }

    /// 물리 좌석과 창 없는 실행 항목을 표시 순서대로 투영하고 변경 시 게시.
    private func rebuildSnapshot(onScreenCGIDs: Set<CGWindowID>? = nil) {
        // 전면 PID는 한 번만 조회하여 모든 창의 활성 강조 판단에 공유.
        let frontmostPID = currentFrontmostPID()
        let onScreen = onScreenCGIDs ?? onScreenWindowIDsProvider() ?? lastOnScreenCGIDs

        // 좌석이 있으면 첫 화면 UUID를 앱에 기록하고 창이 없으면 마지막 화면 유지.
        for pid in appOrder {
            guard let app = apps[pid],
                let home = app.windowOrder.lazy.compactMap({ app.windowsByID[$0]?.displayUUID }).first,
                home != app.lastWindowDisplayUUID
            else { continue }
            apps[pid]?.lastWindowDisplayUUID = home
        }

        let next = AppWindowInventory.snapshot(apps: apps, appOrder: appOrder, frontmostPID: frontmostPID)
        if next == snapshot {
            updateOnScreenWindowIDs(onScreen)
        } else {
            lastOnScreenCGIDs = onScreen
            snapshot = next
        }
    }

    /// 현재 앱을 제외한 일반 앱만 등록 후보로 선택.
    private func isRegularNonSelf(_ app: NSRunningApplication) -> Bool {
        return app.activationPolicy == .regular
            && app.bundleIdentifier != DockWindowEligibilityPolicy.selfBundleIdentifier
    }

    #if DEBUG
    /// 실제 등록 진입점을 지정 앱 하나로 실행하는 테스트 경로.
    func runAdmissionForTesting(source: String, app: NSRunningApplication) {
        admissionAppsForTesting = [app]
        switch source {
        case "seed": seedRunningApps()
        case "scan": scanNonAdmittedApps()
        case "activate": handleAppActivated(app)
        case "launchRetry": scheduleRetryAdmission(app: app, delays: [0])
        default: preconditionFailure("Unknown admission fixture source")
        }
    }

    // MARK: - 테스트용 창 목록 구성

    /// 외부 프로세스 조회 없이 좌석과 변경 세대를 주입하는 테스트 경로.
    func installFixtureForTesting(_ app: AppEntry) {
        apps[app.pid] = app
        if !appOrder.contains(app.pid) { appOrder.append(app.pid) }
        mutationGenerations[app.pid, default: 0] &+= 1
    }

    func fixtureAppForTesting(pid: pid_t) -> AppEntry? {
        apps[pid]
    }

    /// 지정한 AX·CG 관측을 실제 좌석 대조 경로에 전달하는 테스트 진입점.
    @discardableResult
    func reconcileFixtureForTesting(
        pid: pid_t,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        now: Date,
        eligible: [AXWindowSnapshot],
        readOutcome: InventoryAXReadOutcome,
        readMode: InventoryReconcileReadMode = .timed,
        rawAXCgIDs: Set<CGWindowID>? = nil,
        absenceEvidence: [CGWindowID: AbsentSeatProbeEvidence] = [:]
    ) -> Bool {
        reconcileSeats(
            pid: pid,
            cgSnapshot: cgSnapshot,
            now: now,
            source: .periodicReconcile,
            eligible: eligible,
            axReadOutcome: readOutcome,
            readMode: readMode,
            rawAXCgIDs: rawAXCgIDs,
            absenceEvidence: absenceEvidence
        )
    }

    #if DEBUG
    func setSubscribedElementForTesting(pid: pid_t, cgWindowID: CGWindowID, element: AXUIElement?, instanceID: UInt64) {
        var overrides = subscribedElementOverridesForTesting[pid] ?? [:]
        overrides[cgWindowID] = element.map { ($0, instanceID) }
        subscribedElementOverridesForTesting[pid] = overrides
    }

    func takeDueAbsenceProbesForTesting(pid: pid_t) -> [AbsentSeatProbeRequest] {
        takeDueAbsenceProbes(pid: pid)
    }

    func clearFirstHiddenMarksViaHideForTesting(pid: pid_t) {
        handleAppHidden(pid: pid)
    }

    var absenceProbeTimerPIDsForTesting: Set<pid_t> { Set(absenceProbeTimers.keys) }
    #endif

    func scheduleEventReadForTesting(pid: pid_t, source: InventoryReconcileSource) {
        scheduleEventRead(pid: pid, source: source)
    }

    func scheduleFrontmostPollForTesting(pid: pid_t) {
        scheduleFrontmostPoll(pid: pid)
    }

    func minimizeForTesting(pid: pid_t, cgWindowID: CGWindowID) {
        handleWindowMinimized(pid: pid, cgWindowID: cgWindowID)
    }

    func destroyForTesting(pid: pid_t, cgWindowID: CGWindowID) {
        handleWindowDestroyed(pid: pid, cgWindowID: cgWindowID)
    }

    func rebuildSnapshotForTesting(onScreenCGIDs: Set<CGWindowID>? = []) {
        rebuildSnapshot(onScreenCGIDs: onScreenCGIDs)
    }

    @discardableResult
    func refreshDisplayAttributionFromCGForTesting(cgSnapshot: AppTrackerCGWindowSnapshot) -> Bool {
        refreshDisplayAttributionFromCG(cgSnapshot)
    }

    func screenParametersChangedForTesting() {
        handleScreenParametersChanged()
    }

    func hasPendingEventReadForTesting(pid: pid_t) -> Bool {
        pendingEventReads[pid] != nil || trailingEventSources[pid] != nil
    }

    func terminateForTesting(pid: pid_t) {
        handleAppTerminated(pid: pid)
    }

    var eventReadStatePIDsForTesting: Set<pid_t> {
        Set(mutationGenerations.keys).union(pendingEventReads.keys).union(trailingEventSources.keys)
    }

    func setFrontmostPIDForTesting(_ pid: pid_t?) {
        cachedFrontmostPID = pid
    }

    /// CG 새 촬영을 반영한 뒤의 재사용 캐시 상태.
    func cgSnapshotCacheForTesting() -> (probeIDs: Set<CGWindowID>, atUptime: TimeInterval)? {
        cgSnapshotCache.lastProbeForTesting
    }

    func bumpCGEventGenerationForTesting() {
        cgSnapshotCache.invalidate()
    }

    func setObserverActiveForTesting(pid: pid_t, active: Bool) {
        observerActiveOverridesForTesting[pid] = active
    }

    @discardableResult
    func evictIfNonRegularForTesting(pid: pid_t) -> NonRegularEvictionDecision.Verdict {
        evictIfNonRegular(pid: pid)
    }

    func sweepNonRegularZeroSeatEntriesForTesting() {
        sweepNonRegularZeroSeatEntries()
    }

    /// 외부 타이머 없이 지정 CG 스냅샷으로 주기 일괄 조회 실행.
    func runPeriodicBatchForTesting(
        cgSnapshot: AppTrackerCGWindowSnapshot,
        timeoutOverride: TimeInterval? = nil
    ) {
        schedulePeriodicBatchRead(
            cgSnapshot: cgSnapshot,
            timeout: timeoutOverride ?? periodicReconcileTimeout ?? 0.1
        )
    }
    #endif
}
