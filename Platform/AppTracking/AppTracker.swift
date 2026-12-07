import AppKit
import ApplicationServices
import Combine
import CoreGraphics
import Foundation
import os

struct AppEntry {
    let pid: pid_t
    let bundleIdentifier: String?
    let appName: String
    let activationPolicy: NSApplication.ActivationPolicy
    let executablePath: String?
    var windowsByID: [CGWindowID: WindowEntry]
    var windowOrder: [CGWindowID]
    var isHidden: Bool
    /// 影子标签池：上一轮対账时「在 CG 全列表(本 pid, layer 0)、却不在 AXWindows」的窗口 id——
    /// order-out 后台标签的签名。(Not unique: a window on another Space also leaves AXWindows while
    /// staying in CG — seated ids are kept out of the pool for that reason.)
    /// Pass B 折叠判定第二级用它兜住「成员历史被 dock 重启清零」的缺口；每轮从活信号重建，
    /// 不依赖持久化。判定用上一轮的池（最小化爆发瞬间所有标签涌进 AX，本轮现算会是空的）。
    var shadowTabCgIDs: Set<CGWindowID> = []
    /// 这个 app 的窗口最后在哪块屏（display UUID）。窗口全关后「在运行但没窗口」的兜底卡落在这儿
    ///（多屏 ④：有圆点的图标只在一条上，owner 2026-09-02）；把那张卡拖到另一块屏的条上也写这里
    ///（`noteNoWindowHome`）。会话内记忆，不持久化；nil → 投影层落主屏。
    var lastWindowDisplayUUID: String? = nil
}

/// 一个**物理窗口座位**（单座位模型）。`cgWindowID` 是它**当前**的可见标签（= 动作落点），会随
/// 切标签而变；`token` 是座位的稳定身份，一旦分配**永不变**（即使 activeCgID 被顶替）——这就是
/// 切标签/最小化时卡片不跳不裂的根。后台标签【不】单独占座位。
struct WindowEntry {
    var cgWindowID: CGWindowID  // 当前可见标签的 cgID（动作落点），切标签时被顶替
    let token: String  // 物理座位稳定身份（tabgrp-<pid>-<种子cgID>），永不变
    var title: String
    var bounds: CGRect?
    var isMinimized: Bool
    var isFocused: Bool
    /// min/隐藏保留分支里的 AX 连续缺席起始时刻。
    /// 只喂给幽灵座位自愈判定（PhantomSeatDecision，五门槛），重新在 AX 出现随 make() 自然清零。
    var minAbsentSince: Date? = nil
    /// 仅用于诊断：与 `minAbsentSince` 同时置位/清除，标识一次连续 AX 缺席 episode。
    /// 不参与座位签名、折叠或自愈判断。
    var absenceEpisodeID: UUID? = nil
    /// 这个座位是否曾以 min=false 出现在 AX 里（座位延续时继承）。真窗口几乎必然可见过；
    /// 幽灵座位（折叠失手时从 min=true 爆发候选裂出来的）永远是 false——自愈判定的头号门槛，
    /// 同时保护 Safari 式「一最小化就整个离开 AX」的真窗口不被自愈误删。
    var everSeenVisible: Bool = false
    /// 曾经当过这个座位 activeCgID 的标签（切标签被顶替时记入；折叠成功且归属唯一时也学习记入）。
    /// 标签创建即成为活跃标签 ⇒ 每个后台标签都在所属座位历史里。Pass B 折叠优先按此成员关系
    /// 判定，与几何、min 标志无关——豁免「窗口移动/缩放后后台标签 AX 几何过时」与「min 滞后
    /// 竞态」两类折叠失效（分裂 bug 根治）。防 cgID 复用误折叠：真销毁(tombstone)时全局清除、
    /// 每轮对账与 CG 全列表求交集；拽出(tear-out)被赶走的标签【不】记入（它是独立窗口了）。
    var formerCgIDs: Set<CGWindowID> = []
    /// 窗口在哪块屏（display UUID，粗粒度归属键，`WindowDisplayAttribution`）。**只在座位可见时更新**
    /// （AX 读到 min=false 且 app 未隐藏；5s tick 的 CG bounds 遍历；屏参数变化时按已存帧重算），
    /// 最小化 / ⌘H 期间冻结在最后可见的屏（多屏 ④「最小化的卡留在原屏」）。进 `seatSignature`，
    /// **坐标本身永不进指纹**——否则每移动一像素都重建整条。
    var displayUUID: String? = nil
    /// 跨屏拖窗的乐观更新后**冻结**归属键：AX 写帧还在动作队列上飞，这期间落地的读（前台
    /// 轮询 / tick 的 CG 遍历）看到的还是旧位置，不冻结就会把卡弹回来源屏再跳回去。
    /// `.distantFuture` = 钉死到它下次在 AX 里可见为止（AX 拿不到句柄、搬不动的离屏 / 幽灵窗口：
    /// 拖到别的条上就当「改住址」，CG 里那份旧坐标不作数）。
    var displayUUIDHoldUntil: Date? = nil
    /// Absence fallback for a window hidden without a destroy notification (`AbsentSeatReleaseDecision`).
    var absentProbe: AbsentSeatProbeState? = nil
    var createdAt = Date()
}

struct DiagnosticAdmissionRecord: Equatable {
    let verdict: String
    let source: String
    let at: Date
}

protocol AppTrackerProcessProviding: Sendable {
    func isAlive(pid: pid_t) -> Bool
    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity
    /// Whether the process currently runs with the `.regular` activation policy; `nil` when
    /// LaunchServices cannot resolve the pid. Policy only — never liveness (see `isAlive`).
    func isRegularApplication(pid: pid_t) -> Bool?
}

extension AppTrackerProcessProviding {
    /// Unknown is the safe answer: `NonRegularEvictionDecision` treats it as "keep".
    func isRegularApplication(pid: pid_t) -> Bool? { nil }
}

struct LiveAppTrackerProcessProvider: AppTrackerProcessProviding {
    func isAlive(pid: pid_t) -> Bool {
        ProcessLiveness.isAlive(pid: pid)
    }

    func isRegularApplication(pid: pid_t) -> Bool? {
        // One LaunchServices round trip; reached only for a seatless tracked process after a
        // seat release or on the 60s slow scan, never per tick for every app.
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

    func diagnosticApps() -> [AppEntry] {
        appOrder.compactMap { apps[$0] }
    }

    func noteAdmissionVerdict(pid: pid_t, verdict: String, source: String) {
        lastAdmissionVerdictByPID[pid] = DiagnosticAdmissionRecord(verdict: verdict, source: source, at: Date())
    }
    private var appOrder: [pid_t] = []
    private var observers: [pid_t: AppWindowObserver] = [:]
    private var workspaceObservers: [NSObjectProtocol] = []
    private var reconcileTimer: Timer?
    private var frontmostPollTimer: Timer?
    private var isScanningCandidates = false
    private var lifecycleGeneration: UInt64 = 0
    /// Per-pid retry task asking whether a freshly seatless process is still `.regular`
    /// (`scheduleNonRegularEviction`). Ice flips back to `.accessory` right after its settings
    /// window closes, sometimes after our destroy handler has already landed, hence the retries.
    private var nonRegularEvictionTasks: [pid_t: Task<Void, Never>] = [:]
    private static let nonRegularEvictionDelays: [TimeInterval] = [0.2, 0.5, 1.0, 2.0, 5.0]
    /// 动作路径用的 AX 元素旁路缓存。写在这里（盘点读本来就拿着元素），读在
    /// `PlatformActionExecutor`。刻意不进 `DockSnapshot`，理由见 `AXElementCache`。
    private let elementCache = AXElementCache.shared
    private var destroyedCGIDs: [CGWindowID: Date] = [:]
    private static let tombstoneTTL: TimeInterval = 3.0
    /// 幽灵座位自愈门槛：min 保留的座位 AX 连续缺席多久后才允许进入 PhantomSeatDecision 判定
    /// （还要过 everSeenVisible / CG 在场 / AX 读健康 / 有 AX 在场兄弟座位 四道门）。
    private static let phantomReapGrace: TimeInterval = 10.0
    /// Due subscription retries collected during the current main-thread turn; at most one runs.
    private var retryCandidates: [WindowSubscriptionRetryCandidate<AXElementKey>] = []
    private var retryFlushScheduled = false
    private var nextRetryFlushID: UInt64 = 0

    /// 上次重建快照时的 CG on-screen 集合。前台轮询据此发现「切标签」——AX 可能完全不报，
    /// 但 on-screen 集合会即时变化，变了就重建（标签组可见标签随之即时更新）。
    private var lastOnScreenCGIDs: Set<CGWindowID> = []

    /// 物理座位 token 的全局自增序号。保证每个新座位拿到唯一 token（绝不从会复用的 cgID 派生）。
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
    /// 周期对账（5s tick）的 AX 读超时。默认 100ms、限时后台批量读；nil（DOCK_RECONCILE_AX_TIMEOUT_MS=0）
    /// 回退旧路径：主线程逐 pid 不限时同步读。DOCK_EVENT_AX_ASYNC=0 的同步兼容路径同样走旧路径。
    private let periodicReconcileTimeout: TimeInterval?
    /// 周期对账跳读门控（DOCK_RECONCILE_SKIP=0 关闭）。只作用于批读路径；旧同步路径不受影响。
    private let reconcileSkipEnabled: Bool
    private let uptimeProvider: () -> TimeInterval
    /// 在场屏幕表（`DisplayTopologyStore` 那张），屏参数变化时刷新缓存；测试注入固定表。
    private let displayTableProvider: @MainActor () -> WindowDisplayAttribution.Table
    private var displayTable: WindowDisplayAttribution.Table
    private var screenParametersObserver: NSObjectProtocol?

    /// 跳读门控的 per-pid 状态。由**任何来源**的成功全读在 reconcileSeats 尾部刷新
    ///（前台 pid 因 2Hz 前台轮询天然常新、可被周期 tick 跳过）；AX/workspace 事件置脏。
    private struct ReconcileGateState {
        var lastCGIDs: Set<CGWindowID>
        var lastFullReadUptime: TimeInterval
        var dirty: Bool
        var lastReadWasUnread: Bool
        var lastRoundChanged: Bool
        /// Seated cgIDs that were on-screen at the last full read: a seat going off-screen with no
        /// AX event (a window hidden without notifications) must still get a prompt read.
        var lastSeatOnScreenIDs: Set<CGWindowID>
    }

    private var gateStates: [pid_t: ReconcileGateState] = [:]

    /// 前台 app 的事件缓存。`NSWorkspace.frontmostApplication` 每次读都是一趟同步 LS XPC
    /// （改造前：前台轮询 2Hz + 每次 rebuildSnapshot 再各一趟——2026-08-22 真空闲归因里剩余
    /// LS 开销的主源）。didActivate 通知维护（对**所有**激活生效，不限 regular，缓存必须反映
    /// 真实前台）；5s reconcile 用一次真实查询自愈，错过通知的最坏错位 ≤5s，且激活高亮的
    /// 正确性只依赖 rebuildSnapshot 时的取值，事后一定被下一次激活/自愈纠正。
    /// DOCK_FRONTMOST_CACHE=0 回退为每次真实查询。
    private let frontmostCacheEnabled: Bool
    private var cachedFrontmostPID: pid_t?

    /// 事件读路径的 CG 全表复用门控（DOCK_CG_SNAPSHOT_REUSE=0 关闭）。决策与顺序硬规则见
    /// `CGSnapshotReuseDecision`；缓存只被事件读路径的**现拍**刷新（复用轮不刷新年龄，否则
    /// 年龄上限失效），5s reconcile 的批量路径不读不写它。
    private var cgSnapshotCache: CGWindowSnapshotCache

    /// 补扫探测门控（DOCK_SCAN_GATE=0 关闭）状态。memo 只记「无合格窗口」的结论；
    /// dirty 由 workspace 启动通知置位；慢速全扫每 60s 兜一次门控漏洞。
    private let scanGateEnabled: Bool
    private var scanMemos: [pid_t: ScanProbeGateDecision.Memo] = [:]
    private var scanDirtyPIDs: Set<pid_t> = []
    private var lastFullScanUptime: TimeInterval?
    /// 补扫候选名单缓存（pid + bundleID）。`NSWorkspace.runningApplications` 的属性访问
    /// （processIdentifier / bundleIdentifier / isTerminated…）**每个 app 都是一次同步
    /// LaunchServices XPC**——2026-08-22 真空闲归因里它是补扫成本的大头（118/142 样本），
    /// 应用越多越贵。名单只在成员可能变化时重建（启动/退出/收编置脏 + 60s 慢扫兜底），
    /// 安静 tick 完全不碰 NSWorkspace；候选活性用 ProcessLiveness、身份用探测时代际重查兜底。
    private var scanCandidateCache: [(pid: pid_t, bundleID: String?)]?
    #if DEBUG
    /// 测试专用：fixture pid 建不出真 AXObserver，跳读门控的 observerActive 判据用它覆盖。
    private var observerActiveOverridesForTesting: [pid_t: Bool] = [:]
    #endif
    /// `DOCK_ABSENT_SEAT_RELEASE`; only effective on the timed background read path.
    private let absentSeatReleaseEnabled: Bool
    private let absentSeatProber: any AbsentSeatProbing
    /// One coalesced timer per pid for an absence probe due within the next 5s tick.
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
        // 通知先订阅再 seed：seed 期间的启动/退出事件不再漏（addApp 有 apps[pid] == nil guard，重复准入安全）。
        subscribeWorkspaceNotifications()
        // Screen parameters changed: skip one turn before refreshing so `TaskbarScreenOrchestrator`
        // has pushed the shared topology snapshot into the common table first.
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
        // seed 后补扫四轮：挂死 app 在 seed 限时读里会被跳过，补扫用 inventoryWindows 限时读逐步收入。
        for delay in [0.5, 1.0, 2.0, 4.0] {
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
                guard let self, self.lifecycleGeneration == generation else { return }
                self.scanNonAdmittedApps()
            }
        }
    }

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

    // MARK: - Tombstone

    private func isTombstoned(_ cgID: CGWindowID) -> Bool {
        guard let removedAt = destroyedCGIDs[cgID] else { return false }
        return Date().timeIntervalSince(removedAt) <= Self.tombstoneTTL
    }

    private func purgeStaleTombstones() {
        let now = Date()
        destroyedCGIDs = destroyedCGIDs.filter { _, date in
            now.timeIntervalSince(date) <= Self.tombstoneTTL
        }
    }

    /// cgID 会被系统复用：窗口真销毁时立刻从所有座位历史(formerCgIDs)和影子标签池里清除该
    /// cgID，防止它复用到新窗口后被成员/影子池折叠误吸。跨 pid 清（cgID 全局唯一、复用不认进程）。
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

    /// 「同 pid + 逐像素相同 frame」键。物理座位据此认领"切标签顶替"的新当前标签：同一物理窗口的
    /// 各标签 frame 完全一致，新当前标签会出现在座位当前的 frame 上。
    private func frameKey(_ pid: pid_t, _ bounds: CGRect?) -> String? {
        guard let b = bounds else { return nil }
        return
            "\(pid)|\(Int(b.origin.x.rounded())):\(Int(b.origin.y.rounded())):\(Int(b.size.width.rounded())):\(Int(b.size.height.rounded()))"
    }

    /// 物理座位对账（单座位模型 · 拽标签根治 step 1）。把一个 app 当前的 AX 合格窗口收敛成
    /// 「一个物理窗口 = 一个座位」。座位锚在 frame、token 一旦分配不随当前标签 cgID 变：
    /// - **切标签**：旧 activeCgID 离开 AX、新 cgID 在同 frame 顶上 → 座位原地换 activeCgID，token 不变（卡不跳）。
    /// - **拖当前标签出去**：旧 activeCgID 移到新 frame、另一标签在旧 frame 顶上 → 座位留旧 frame 换新标签，
    ///   旧 activeCgID 被「赶出」成新座位（拽出分卡）。
    /// - **最小化/后台无人顶替**：CG 还在就保座位标最小化，CG 没了才删（Safari 最小化不丢卡）。
    /// - 后台标签【不】单独留座位。同 frame 有多个老座位（窗口重叠）时不顶替、宁可新建，避免误并。
    /// 返回 true 表示座位集合或关键属性变了（调用方据此决定是否重建快照）。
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
        // 影子标签池按【上一轮】的快照判定：最小化爆发瞬间所有标签涌进 AX，本轮现算池子会是空的。
        let shadowPool = app.shadowTabCgIDs
        let unreadIssue = issueUnreadStreaks[pid, default: IssueUnreadStreak()].read(
            source: source,
            timed: readMode == .timed,
            unread: axReadOutcome.kind == .unread
        )
        issueLog.record(unreadIssue, bundleID: app.bundleIdentifier, at: now)
        if axReadOutcome.kind == .unread {
            // An unread AX round is unknown, never evidence of absence. In particular it must not
            // start grace periods, update the shadow-tab pool, or advance phantom healing.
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

        // 顺手把 AX 元素喂给动作路径的旁路缓存（见 `AXElementCache` 的注释）。这里是唯一的写入点：
        // 这一轮已经过了 `.unread` 早退闸，元素是真读到的。**不因为某个 cgID 这轮没出现在 AX 里就删**
        // ——Safari 系窗口最小化后会整个离开 AXWindows，那正是缓存最该发挥作用的时刻。出列只认
        // CG 全列表（下面那行 retain）、destroy 通知和进程消失。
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
        // history = 座位延续时继承的「曾任活跃标签」集合。与 CG 全列表求交集：真关掉的标签
        // 随之出列，防 cgID 复用后被误折叠进旧座位。wasEverVisible = 座位此前是否可见过（延续时
        // 继承）；本次以 min=false 现身也算——幽灵座位永远凑不齐这个标记（自愈判定的头号门槛）。
        func make(
            token: String,
            _ s: AXWindowSnapshot,
            previousTitle: String? = nil,
            history: Set<CGWindowID> = [],
            wasEverVisible: Bool = false,
            previousDisplayUUID: String? = nil,
            previousHoldUntil: Date? = nil
        ) -> WindowEntry {
            // 归属键只在可见时跟着帧走；最小化 / 隐藏沿用上一座位的值（冻结在最后可见的屏）；
            // 跨屏拖窗的乐观键在冻结期内也不动；钉死的（`.distantFuture`）要等这次 AX 真读到可见帧才放开。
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
        // 某 frame 当前有几个老座位认领（>1 = 窗口重叠歧义，切标签顶替时跳过，保守不误并）
        func seatsAtFrame(_ key: String) -> Int {
            app.windowOrder.filter { fk(app.windowsByID[$0]?.bounds) == key }.count
        }

        // 当前 activeCgID 仍在 AX 里的座位数——幽灵自愈的「兄弟座位在场」门槛（幽灵自己缺席，天然不计入）。
        let axPresentSeatCount = app.windowOrder.filter { eligibleByCgID[$0] != nil }.count
        var healedSeats: [(cgID: CGWindowID, token: String, episodeID: UUID)] = []
        var releasedSeats: [(seat: WindowEntry, reason: InventorySeatReleasedReason)] = []
        var tearOutCgIDs: Set<CGWindowID> = []
        // 并入标签释放的座位 → 归属座位（成员学习，Pass A 结束后统一回写，owner 可能还没落座）。
        var mergedIntoOwner: [(cgID: CGWindowID, ownerActiveCgID: CGWindowID)] = []
        // TabMergeDecision 的兄弟视角：本轮 AX 在场的老座位，帧取本轮 AX 快照（座位里的可能过时）。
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

        // Pass A：每个老座位尝试延续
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
                // X 仍可见。检查「拖当前标签出去」：X 移到了新 frame，旧 frame 上来了别的合格窗口 Y。
                // **跨屏搬窗冻结期内不撕**（`displayUUIDHoldUntil` 有效 / 钉死）：那次移帧是我们自己写的，
                // 座位必须跟着 X 走——否则座位留在旧帧改认 Y、还继承刚写成目标屏的键和冻结，X 落到 Pass B
                // 新建座位：两张卡都在目标条，冻结一过旧座位又跳回来源屏（owner 2026-09-03，多标签访达）。
                let moveHeld = seat.displayUUIDHoldUntil.map { $0 == .distantFuture || $0 > now } ?? false
                if let seatKey, fk(snapX.bounds) != seatKey, !moveHeld,
                    let Y = eligible.first(where: { s in
                        guard let c = s.cgWindowID, c != X, !usedEligible.contains(c) else { return false }
                        return fk(s.bounds) == seatKey
                    }), let yc = Y.cgWindowID
                {
                    // 座位留旧 frame、顶替成 Y，token 不变。X 被赶出成独立窗口 → 【不】记入历史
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
                    // 接手新 activeCgID 必须订阅，理由见下面顶替分支
                    subscribeWindow(pid: pid, element: Y.element, cgWindowID: yc, context: reconcileContext)
                    tearOutCgIDs.insert(X)
                    // X 不标 used → 落到 Pass B 成新座位（被赶出去的当前标签）
                } else {
                    // 普通：跟着 X（frame 可移动）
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
                    // A continuing seat re-subscribes too: after an order-out/order-in blink the window
                    // answers with a new AX element and the old one's notifications never fire again —
                    // without this the next real order-out goes unnoticed and the seat is held forever.
                    subscribeWindow(pid: pid, element: snapX.element, cgWindowID: X, context: reconcileContext)
                }
            } else {
                // X 离开 AX：旧 frame 有没有新当前标签顶上 → 切标签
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
                    // 顶替，token 不变 → 卡不跳。X 是切走的后台标签 → 记入历史（关标签有
                    // tombstone / 已离开 CG，make 的交集会把真关掉的挡在门外）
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
                    // 接手的 Y 必须在这里订阅每窗口通知（destroy/min/demin/title 只在接手 activeCgID 的三处订阅：新建座位、顶替、拖出替换）。
                    // 否则 Y 关掉时没有 destroy 通知 → 没有 tombstone；Ghostty 关掉的窗口还赖在 CG 全列表里，
                    // 座位会走「仍在 CG」保留分支永久留下幽灵卡（2026-08-23 最小化标签组关最后一个标签实测）。
                    subscribeWindow(pid: pid, element: Y.element, cgWindowID: yc, context: reconcileContext)
                } else if cgSnapshot.captureFailed && !isTombstoned(X) {
                    // CG 조회 실패는 창이 사라졌다는 근거가 아니므로 기존 좌석과 이력 유지.
                    place(seat)
                } else if cgIDs.contains(X) && !isTombstoned(X) {
                    // X 离开 AX 但仍在 CG。区分「最小化/隐藏(保座位)」vs「关窗后窗口赖在 CG(该删)」:
                    // 信号 = 离开 AX 前最后一次是不是 min(最小化会先经 Miniaturized 通知标 min；关窗不会)。
                    seat.formerCgIDs.formIntersection(cgIDs)  // 历史防复用：出 CG 即出列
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
                        // 幽灵座位自愈：从未可见过 + AX 连续缺席够久 + app 没挂死 + 有 AX 在场
                        // 兄弟座位 → 判定为折叠失手裂出来的幽灵，释放（不 place）。真最小化/隐藏
                        // 的窗口过不了 everSeenVisible 或兄弟门槛，照旧无限期保座位。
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
                            place(seat)  // 真最小化(Safari 离开 AX)/ 应用隐藏 → 保座位
                        }
                    } else {
                        // 未最小化、app 未隐藏却离开 AX：先问是不是被合并进了别的窗成后台标签
                        // （TabMergeDecision：CG 说不在屏上 + CG bounds 与某 AX 在场兄弟座位同 frame）。
                        // 是 → 释放，否则一扇窗两张卡、之后每切一次标签再裂一张。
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
                            // AX 成功不代表窗口清单完整。只要 CG 仍确认当前 activeCgID 存在且没有
                            // destroy tombstone，就保留原座位；AX 缺席永远不能自行证明窗口已关闭。
                            // The one exception is a confirmed dead element (`AbsentSeatReleaseDecision`).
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
                    // 连 CG 都没了 → 真关闭，丢弃。
                    releasedSeats.append((seat, .leftCGList))
                }
            }
        }

        // Pass B：没被认领的合格窗口 → 新座位（新窗口 / 被赶出去的当前标签）。
        // token 用全局自增序号,【绝不从 cgID 派生】——cgID 会被复用,从它派生会撞车（实测:旧座位
        // 种子=68、activeCgID 已换成 60,后来 68 独立成窗又生成同名 token → 两座位撞一张卡）。
        // **最小化折叠**：最小化一个多标签窗口时,Ghostty 会把该窗口的【所有标签】一下子都暴露成
        // AX 窗口(平时只暴露当前标签)。它们都 min=true——是同一个(已最小化)窗口的后台标签,折叠进
        // 已落座的座位,不另建座位（否则有几个标签就裂几张卡）。
        // 判定三级(TabFoldDecision)：成员关系(曾任该座位活跃标签,与几何无关) → frame 精确匹配
        // → 尺寸兜底(同宽高+屏幕外,救"窗口移动后后台标签 AX 坐标过时")。折叠且归属唯一时把
        // 候选记入座位历史(成员学习),下次折叠不再依赖几何。
        // 非 min 的同 frame 窗口是"两个独立窗口重叠"的合法场景,照常各自建座位。
        // 并入标签的成员学习：归属座位这轮一定在 Pass A 落座（它 AX 在场），在 Pass B 之前回写，
        // 同一轮若紧接着最小化爆发也能按成员折叠。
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
                usedEligible.insert(c)  // 后台标签 → 折叠进已有座位,不另建
                if let owner { newByID[owner]?.formerCgIDs.insert(c) }  // 成员学习
            case .newSeat:
                let hadPlacedSeat = !placedForFold.isEmpty
                if s.isMinimized, !placedForFold.isEmpty {
                    // 诊断（常驻）：min=true 候选在已有落座座位时四级判定全失败走到新建座位 =
                    // 潜在分裂点，dump 全部判定输入抓现场。placed 为空（seed 时本就最小化的
                    // 独立窗口）是正确新建，不打。正常路径零输出——别再当遗留清掉。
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

        // 幽灵自愈归档：恰有唯一 AX 在场座位时把释放的 cgID 记入其历史（下次爆发按成员秒折），
        // 多座位歧义则不学习——释放的 id 反正会回到影子池，照样被池挡住。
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

        // 影子标签池滚动到下一轮（本轮判定用的是旧池）。健康门槛：AX 一个窗口都没读到而 CG
        // 还有（app 挂死/AX 读失败）→ 本轮不动池子。规则：出 CG（真关闭）→ 出池；以 min=false
        // 现身 AX（活跃标签/真可见窗口/拽出标签）→ 出池；在 CG 却不在 AX 且不是在座 activeCgID
        // （min 保留的 Safari 式真窗口、grace 暂留座位不入池，防座位丢失后被误折叠）→ 入池。
        // min=true 现身 AX 的不出池——那正是最小化爆发时刻，池子要撑住整个最小化期。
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

        // Subscription hygiene against cgWindowID reuse. Keep this round's seats and AX-present
        // windows even if this round's CG capture predates them (a periodic batch captures CG before
        // its AX reads land), and skip entirely when the capture failed.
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
        // Last seat gone → ask (with retries) whether the process is still `.regular`; a menu-bar
        // app that flipped back to `.accessory` must not keep projecting an `app-*` fallback chip.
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

    /// The absence fallback for a seat held in the "left AX, not minimized, not hidden, still in CG"
    /// branch. Returns true when the seat is to be released (`AbsentSeatReleaseDecision.release`).
    /// Candidates are only created from reads that carry the raw (pre-filter) AX id set; a window
    /// still in raw `AXWindows`, on-screen, or never subscribed is not a candidate.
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

    private func subscribedElement(pid: pid_t, cgWindowID: CGWindowID) -> (element: AXUIElement, instanceID: UInt64)? {
        #if DEBUG
        if let overrides = subscribedElementOverridesForTesting[pid] { return overrides[cgWindowID] }
        #endif
        return observers[pid]?.subscribedElement(cgWindowID: cgWindowID)
    }

    /// Picks this pid's due absence probes (earliest first, at most `maxProbesPerRead`) for a read
    /// being dispatched now, and charges their budget at dispatch: a landing that is later
    /// discarded must not make the same candidate eligible again on the next read.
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

    private func hasDueAbsenceProbe(pid: pid_t) -> Bool {
        guard absentSeatReleaseEnabled, let app = apps[pid] else { return false }
        let now = uptimeProvider()
        return app.windowOrder.contains { (app.windowsByID[$0]?.absentProbe?.nextProbeUptime ?? .infinity) <= now }
    }

    /// After a landing: dispatch a read now if a probe is due, or arm one timer for the earliest
    /// probe due before the next 5s tick (later ones are dispatched by `reconcile()`).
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

    private func cancelAbsenceProbeTimer(pid: pid_t) {
        absenceProbeTimers.removeValue(forKey: pid)?.cancel()
    }

    /// Minimize / restore / create / destroy / hide / unhide change what a pending "hidden" mark
    /// meant, and none of their handlers runs `reconcileSeats`, so the marks are dropped here.
    private func clearFirstHiddenMarks(pid: pid_t) {
        guard var app = apps[pid] else { return }
        var touched = false
        for id in app.windowOrder where app.windowsByID[id]?.absentProbe?.firstHidden != nil {
            app.windowsByID[id]?.absentProbe?.firstHidden = nil
            touched = true
        }
        if touched { apps[pid] = app }
    }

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

    private func clearInventoryDiagnostics(pid: pid_t) {
        issueUnreadStreaks.removeValue(forKey: pid)
        lastAdmissionVerdictByPID.removeValue(forKey: pid)
        reconcileOrdinalsByPID.removeValue(forKey: pid)
        lastReconcileAtByPID.removeValue(forKey: pid)
        shadowPoolDiagnosticsByPID.removeValue(forKey: pid)
        heldLogDeduplicator.removeAll(pid: pid)
    }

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

    private func recordProcessGoneSeats(app: AppEntry) {
        let snapshot = inventorySeatReleaseSnapshot(app: app)
        for payload in InventorySeatReleasePlan.processGonePayloads(for: snapshot) {
            inventoryLog.record(.seatReleased(payload))
        }
    }

    /// 座位集合的轻量指纹（顺序 + token + 标题 + 最小化/焦点 + 所在屏），用来判断这次对账有没有实际变化。
    /// 所在屏是粗粒度的 display UUID；**坐标本身永不进指纹**。
    private func seatSignature(_ app: AppEntry) -> String {
        app.windowOrder.map { id -> String in
            let e = app.windowsByID[id]
            return
                "\(id):\(e?.token ?? ""):\(e?.title ?? ""):\(e?.isMinimized == true ? 1 : 0):\(e?.isFocused == true ? 1 : 0):\(e?.displayUUID ?? "")"
        }.joined(separator: "|")
    }

    // MARK: - Display attribution（多屏 ④）

    /// Display changes the CG pass proposed on the previous tick, waiting for a second tick to agree.
    private var pendingCGDisplayKeys: [CGWindowID: String] = [:]

    /// 5s tick: re-attribute **every** visible seat from its CG bounds, covering pids the skip gate left
    /// without an AX read (a background app's window moved to another display). Changes only the key —
    /// never `bounds` (the AX frame `frameKey` / `seatsAtFrame` rely on) and never the skip-gate state.
    /// No CG bounds / bounds touching no display → the old key stays.
    ///
    /// A new key applies only when two consecutive ticks agree. While a window minimizes or restores its
    /// CG bounds are not a position: they travel to the system Dock and back (~0.5s), crossing onto the
    /// Dock's display, and the AX `min=true` read lands only after the animation — a single mid-animation
    /// tick would move the seat and the minimize would then freeze it on the wrong display.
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

    /// 屏参数变化（拔插 / 换主屏 / 排列变）：换屏表，可见座位按已存 AX 帧重算；算不出的保留旧键
    /// （投影层会把指向已拔屏的键落到主屏）。不读 AX、不拍 CG。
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

    /// 跨屏拖窗（`AppRuntime.moveWindow`）的乐观更新：用户动作直接写归属键并发布，卡当场跳到目标条，
    /// 不等下一次读。`.brief` 冻结 `displayMoveHold` 这么久（AX 写帧在动作队列上飞，期间落地的读还看着旧位置）；
    /// `.untilVisible` 钉死到它下次在 AX 里可见（AX 拿不到句柄的离屏 / 幽灵窗口：拖动 = 改住址）；
    /// 写失败由调用方用旧键 `.none` 回滚（真值随后由 AX / CG 读校正）。只认在册座位。
    static let displayMoveHold: TimeInterval = 1.5

    enum DisplayKeyHold { case none, brief, untilVisible }

    /// 「在运行但没窗口」的兜底卡 / 运行中的保留占位被拖到另一块屏的条上：这个 bundle 下所有进程的
    /// 「窗口最后在哪块屏」都改成那块屏并发布（同一 bundle 的兜底卡只有一张，按 bundle 记才不会换 pid 就丢）。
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

    /// 跨屏拖窗的 AX 写帧失败后的裁决：窗口此刻在屏上（用户看得见的真窗口）→ 回滚到来源屏；
    /// 不在屏上（离屏 / 幽灵座位）→ 没东西可搬，当「改住址」钉死到目标屏。
    enum FailedMoveVerdict: Equatable { case rolledBack, pinnedToTarget, seatGone }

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

    // MARK: - Seed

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

    // MARK: - Workspace Notifications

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

    // MARK: - Workspace Handlers

    private func handleAppLaunched(_ app: NSRunningApplication) {
        guard isRegularNonSelf(app) else { return }
        scanDirtyPIDs.insert(app.processIdentifier)
        scanCandidateCache = nil
        if FinderWindowRules.isFinder(bundleIdentifier: app.bundleIdentifier) {
            // Remove any stale Finder entry left over from a quit/relaunch cycle,
            // then add the fresh entry with the new pid.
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

    private func handleAppActivated(_ app: NSRunningApplication) {
        guard isRegularNonSelf(app) else { return }
        guard apps[app.processIdentifier] == nil else {
            markReconcileGateDirty(pid: app.processIdentifier)
            rebuildSnapshot()  // frontmost changed → active highlight update
            return
        }
        addApp(app)
        scheduleEventRead(pid: app.processIdentifier, source: .initialEnumeration)
        rebuildSnapshot()
    }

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

        // Finder relaunches immediately via launchd. Keep the entry (no windows) so the chip
        // stays visible during the gap. handleAppLaunched will replace this stale entry with
        // the new pid when Finder comes back up.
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

    private func handleAppHidden(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        apps[pid]?.isHidden = true
        rebuildSnapshot()
    }

    private func handleAppUnhidden(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        apps[pid]?.isHidden = false
        rebuildSnapshot()
    }

    // MARK: - App Management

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

    // MARK: - Non-Regular Eviction

    /// The system Dock drops a process the moment it leaves `.regular`; a seatless `AppEntry` would
    /// otherwise keep its `app-*` fallback chip for the process's whole life (`reconcile()` only
    /// removes dead pids). Retries cover the policy flipping slightly after the window close.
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

    private func sweepNonRegularZeroSeatEntries() {
        for pid in appOrder where apps[pid]?.windowOrder.isEmpty == true {
            evictIfNonRegular(pid: pid)
        }
    }

    // MARK: - Window Enumeration

    private func enumerateWindows(for pid: pid_t, source: InventoryReconcileSource) {
        guard apps[pid] != nil else { return }
        let cgSnapshot = cgSnapshotProvider()
        if readAndReconcileSynchronously(pid: pid, cgSnapshot: cgSnapshot, now: Date(), source: source) {
            rebuildSnapshot(after: cgSnapshot)
        }
    }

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

    // MARK: - Window Subscriptions

    /// Every seat placement with an AX element in hand goes through here (new seat, tab takeover,
    /// tear-out replacement, plain continuation). Initial / renewal attempts run inside the reconcile;
    /// a due retry is queued and at most one runs after this main-thread turn (`flushRetryCandidates`).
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
            // Runs after the whole landing (single event read, periodic batch, scan or seed), so the
            // pick sees every pid that landed together.
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.lifecycleGeneration == generation else { return }
                    self.flushRetryCandidates()
                }
            }
        }
    }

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

    // MARK: - AX Event Handlers

    private func handleWindowCreated(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        scheduleEventRead(pid: pid, source: .windowCreated)
    }

    private func handleWindowDestroyed(pid: pid_t, cgWindowID: CGWindowID) {
        guard apps[pid] != nil else { return }
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        invalidateEventReads(pid: pid)
        destroyedCGIDs[cgWindowID] = Date()
        purgeFromSeatHistories(cgWindowID)
        // 真关掉了才删元素缓存。destroy 通知可能早于 CG 全列表更新，所以这里显式删一次，
        // 不等下面 reconcileSeats 里的 CG 求交。
        elementCache.remove(pid: pid, cgWindowID: cgWindowID)
        // 不直接删座位：若这是某标签窗口的当前标签被关、而同一物理窗口还有别的标签顶上，
        // reconcileSeats 会让座位原地换 activeCgID、保住 token（卡不闪不换身份）。整窗关掉则真删。
        // 对账走限时后台事件读（同 created / focus / title）：以前这里在主 actor 上直接
        // `reconcileSeats` 走不限时读，被关窗口的 App 若正卡住，任务条主线程最长冻 ~12s。
        scheduleEventRead(pid: pid, source: .windowDestroyed)
    }

    private func handleWindowMinimized(pid: pid_t, cgWindowID: CGWindowID) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        invalidateEventReads(pid: pid)
        apps[pid]?.windowsByID[cgWindowID]?.isMinimized = true
        apps[pid]?.windowsByID[cgWindowID]?.isFocused = false
        rebuildSnapshot()
    }

    private func handleWindowDeminiaturized(pid: pid_t, cgWindowID: CGWindowID) {
        markReconcileGateDirty(pid: pid)
        clearFirstHiddenMarks(pid: pid)
        invalidateEventReads(pid: pid)
        apps[pid]?.windowsByID[cgWindowID]?.isMinimized = false
        rebuildSnapshot()
    }

    private func handleFocusedWindowChanged(pid: pid_t) {
        markReconcileGateDirty(pid: pid)
        scheduleEventRead(pid: pid, source: .focusChanged)
    }

    private func handleTitleChanged(pid: pid_t, cgWindowID: CGWindowID) {
        markReconcileGateDirty(pid: pid)
        scheduleEventRead(pid: pid, source: .titleChanged)
    }

    private func markReconcileGateDirty(pid: pid_t) {
        gateStates[pid]?.dirty = true
        cgSnapshotCache.invalidate()
    }

    private func invalidateEventReads(pid: pid_t) {
        guard apps[pid] != nil else { return }
        mutationGenerations[pid, default: 0] &+= 1
        // The in-flight read now lands as `.skipped`, so whatever it was fetching must be fetched
        // again. Dropping it lost a destroy's follow-up read whenever a minimize of another window
        // landed first (orderOut + miniaturize in one burst): the next periodic read came after the
        // 3s tombstone and the hidden window's seat was held for the app's lifetime.
        if let inFlight = pendingEventReads[pid], trailingEventSources[pid] == nil {
            trailingEventSources[pid] = inFlight.source
        }
    }

    private func discardEventReads(pid: pid_t) {
        pendingEventReads.removeValue(forKey: pid)
        trailingEventSources.removeValue(forKey: pid)
        mutationGenerations.removeValue(forKey: pid)
    }

    private func scheduleEventRead(pid: pid_t, source: InventoryReconcileSource) {
        guard apps[pid] != nil else { return }
        guard eventAXAsyncEnabled || source == .initialEnumeration else {
            enumerateWindows(for: pid, source: source)
            return
        }
        if pendingEventReads[pid] != nil {
            // Coalesce any burst while a read is in flight into exactly one read using the latest
            // event source. Completion consumes and clears this slot before starting it.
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
            // Absence probes run only on a readable round, after the AX list and before the CG
            // capture: a window shown again meanwhile is then on-screen in the table that decides.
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
        case staleToken  // token 已被 invalidate/顶替：整次落地作废（trailing 由新在途读负责）
        case skipped  // token 吻合已消费，但代际/进程身份不符 → 不动任何状态
        case reconciled(seatsChanged: Bool)
    }

    /// 落地一次后台限时读的公共核心：校验并消费 pending token，过 mutation 代际与进程身份检查后
    /// 跑 reconcileSeats。**不**重建快照、**不**消费 trailing——单发路径（事件/前台轮询）要叠加
    /// on-screen 强刷，批量路径（周期对账）整批只重建一次，各自在外面收尾。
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

    private func consumeTrailingEventRead(pid: pid_t) {
        if let trailingSource = trailingEventSources.removeValue(forKey: pid), apps[pid] != nil {
            scheduleEventRead(pid: pid, source: trailingSource)
        }
    }

    // MARK: - Reconcile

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

    // 前台快轮询：原生标签组（如 Ghostty）切标签时 AX 可能完全不报，且 min 误报滞后数秒。
    // 真相在 CG on-screen 集合——切标签时它即时变化。对前台 app 以 0.5s 检测：on-screen 变了
    //（切了标签）就重建，标签组可见标签随之即时更新。同时顺带补 AX 标题/焦点。前台是非跟踪
    // app 时整个 tick 直接退出（无人值守测量因此可能整段失活——每臂必须记录并固定前台 app）。
    // 安静 tick 的 CG 全表由 CGSnapshotReuseDecision 门控复用，AX 读照常。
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

    private func currentFrontmostPID() -> pid_t? {
        guard frontmostCacheEnabled else {
            return NSWorkspace.shared.frontmostApplication?.processIdentifier
        }
        if let cached = cachedFrontmostPID { return cached }
        let live = NSWorkspace.shared.frontmostApplication?.processIdentifier
        cachedFrontmostPID = live
        return live
    }

    /// 5s 一次的真实查询自愈（reconcile tick 里调）。live 为 nil（瞬态无前台）时保留旧值。
    private func refreshFrontmostCache() {
        guard frontmostCacheEnabled else { return }
        if let live = NSWorkspace.shared.frontmostApplication?.processIdentifier {
            cachedFrontmostPID = live
        }
    }

    private func pollFrontmostApp() {
        guard AXIsProcessTrusted() else { return }
        guard let pid = currentFrontmostPID(), apps[pid] != nil else { return }

        scheduleFrontmostPoll(pid: pid)
    }

    private func scheduleFrontmostPoll(pid: pid_t) {
        guard apps[pid] != nil else { return }

        // Keep the 0.5s cadence, but never perform the full AXWindows read on the main actor.
        // Slow frontmost apps previously blocked SwiftUI animation for 200-400ms every tick.
        if eventAXAsyncEnabled {
            scheduleEventRead(pid: pid, source: .frontmostPoll)
            return
        }

        // 单座位模型下：标签窗口切标签 = 座位 activeCgID 被顶替，reconcileSeats 即时收敛。
        // 前台 app 每 0.5s 跑一次,切标签/最小化/拽出都能秒级反映(不再依赖 AX 事件可靠性)。
        let cgSnapshot = cgSnapshotProvider()
        var changed = readAndReconcileSynchronously(
            pid: pid,
            cgSnapshot: cgSnapshot,
            now: Date(),
            source: .frontmostPoll
        )
        // on-screen 变了(切了标签)也强制刷新一次,兜住座位指纹没变但可见标签换了的边角。
        if !cgSnapshot.captureFailed, cgSnapshot.onScreenWindowIDs != lastOnScreenCGIDs { changed = true }
        if changed { rebuildSnapshot(after: cgSnapshot) }
    }

    private func reconcile() {
        guard AXIsProcessTrusted() else { return }
        purgeStaleTombstones()
        refreshFrontmostCache()
        let now = Date()
        var changed = false

        // Remove entries for processes that no longer exist. This handles multi-process apps where
        // didTerminateApplicationNotification fires for the host pid while the window was tracked
        // under a different pid — the workspace notification removes the wrong entry and the
        // tracked pid's app entry stays indefinitely.
        var deadPIDs: [pid_t] = []
        for pid in appOrder {
            if !processProvider.isAlive(pid: pid) {
                // Finder's entry is intentionally kept alive across quit/relaunch cycles
                // (handleAppTerminated clears windows but preserves the slot).
                if FinderWindowRules.isFinder(bundleIdentifier: apps[pid]?.bundleIdentifier) { continue }
                deadPIDs.append(pid)
                logger.info("reconcile: pid=\(pid) no longer exists (POSIX kill(0) == ESRCH), removing stale entry")
            }
        }
        for pid in deadPIDs {
            // 批量删除 AppEntry 前，按 windowOrder 为每个 seat 写一条 seatReleased(.processGone)。
            // 该路径没有本轮 AX/CG 采样，也没有 InventoryReconcileContext——只有内存中已有的座位状态，
            // 绝不伪造未采样字段为 0/false。日志身份用稳定的 pid + seatToken。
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

        // Snapshot CG window state once for the entire reconcile pass.
        let cgSnapshot = cgSnapshotProvider()
        // AX 조회를 생략한 PID까지 포함하여 모든 가시 좌석의 화면 귀속 갱신.
        if !cgSnapshot.captureFailed {
            updateOnScreenWindowIDs(cgSnapshot.onScreenWindowIDs)
            if refreshDisplayAttributionFromCG(cgSnapshot) { changed = true }
        }

        if let timeout = periodicReconcileTimeout, eventAXAsyncEnabled {
            // 死进程清扫的删除立即上屏，不等批读落地。
            if changed { rebuildSnapshot(after: cgSnapshot) }
            // Due absence probes ride single-pid reads; the batch then skips those pids (in flight).
            for pid in appOrder where pendingEventReads[pid] == nil && hasDueAbsenceProbe(pid: pid) {
                scheduleEventRead(pid: pid, source: .absenceProbe)
            }
            schedulePeriodicBatchRead(cgSnapshot: cgSnapshot, timeout: timeout)
        } else {
            // 旧路径（DOCK_RECONCILE_AX_TIMEOUT_MS=0 或 DOCK_EVENT_AX_ASYNC=0）：主线程逐 pid 不限时同步读。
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

    /// 周期对账的批量后台读：已有在途读的 pid 跳过（其落地自带更新数据），其余批量注册
    /// pending token 后在**一个** detached task 里串行限时读，整批一次落地、至多一次重建。
    /// 批读在途期间到达的 AX 事件照常并入 trailing（单 pid 单在途不变）；下一 tick 里
    /// 尚未落地的 pid 因 pending 存在被跳过，天然不堆积。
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

    /// 静默跳读判定（纯决策：PeriodicReconcileSkipDecision，八个条件全过才跳）。
    /// 跳过 = 本轮不为该 pid 排 AX 读；所有状态保持不推进（与 `.unread` 同语义）。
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

    /// Periodic skipping assumes AX events cover the pid; a seat whose subscription is incomplete
    /// breaks that assumption. No observer (tests, or no Accessibility trust) keeps today's answer.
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

    /// `cgSnapshot`：reconcile tick 把当轮 CG 捕获传进来 → 走探测门控（CG 在场判据 + 记忆）并
    /// 复用该捕获做收编；传 nil（启动后的四轮补扫）→ 完全绕过门控与记忆，收编时自拍快照——
    /// 与改造前逐位一致。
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
                // Catches a process that was seatless when it left `.regular` (no seat release
                // to trigger the event-driven check) — one policy read per seatless entry per 60s.
                sweepNonRegularZeroSeatEntries()
            }
        }
        // 백그라운드 조회 중 PID가 재사용될 수 있어 탐색 당시 프로세스 세대도 함께 보관.
        let candidates: [ScanAdmissionDecision.ProcessIdentity]
        if let cgSnapshot, scanGateEnabled {
            // 门控路径：候选名单走缓存（见 scanCandidateCache 注释），失效或慢扫到期才重新
            // 枚举 NSWorkspace。缓存里的过期项（已收编 / 已死）逐 tick 廉价过滤掉。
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
            // 旁路（启动补扫轮 / DOCK_SCAN_GATE=0）：与改造前逐位一致，现场全量枚举。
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

    /// 一次真实的 NSWorkspace 枚举（每 app 属性访问都是同步 LS XPC，别在安静 tick 调它）。
    private func enumerateScanCandidates() -> [(pid: pid_t, bundleID: String?)] {
        runningApplications.compactMap { app in
            let pid = app.processIdentifier
            guard isRegularNonSelf(app), !app.isTerminated, apps[pid] == nil else { return nil }
            return (pid, app.bundleIdentifier)
        }
    }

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

    // MARK: - Snapshot Building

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

    private func rebuildSnapshot(onScreenCGIDs: Set<CGWindowID>? = nil) {
        // Read frontmost PID once; passed to windowStatus to determine active highlight
        let frontmostPID = currentFrontmostPID()
        let onScreen = onScreenCGIDs ?? onScreenWindowIDsProvider() ?? lastOnScreenCGIDs

        var windows: [WindowID: WindowRecord] = [:]
        var orderedWindowIDs: [WindowID] = []
        let fallbackByPID = Dictionary(
            uniqueKeysWithValues: AppFallbackChipDecision.fallbacks(
                for: appOrder.compactMap { pid in
                    apps[pid].map { app in
                        AppFallbackChipDecision.Process(
                            pid: pid,
                            bundleID: app.bundleIdentifier,
                            appName: app.appName,
                            hasSeats: !app.windowOrder.isEmpty,
                            isFrontmost: pid == frontmostPID
                        )
                    }
                }
            ).map { ($0.pid, $0) }
        )

        // 记住每个 app 的窗口最后在哪块屏：有座位时跟着第一个有归属键的座位走，没座位时保留。
        for pid in appOrder {
            guard let app = apps[pid],
                let home = app.windowOrder.compactMap({ app.windowsByID[$0]?.displayUUID }).first,
                home != app.lastWindowDisplayUUID
            else { continue }
            apps[pid]?.lastWindowDisplayUUID = home
        }

        for pid in appOrder {
            guard let app = apps[pid] else { continue }

            if app.windowOrder.isEmpty {
                guard let fallback = fallbackByPID[pid] else { continue }
                let id = WindowID(rawValue: fallback.windowID)
                windows[id] = WindowRecord(
                    id: id,
                    appID: AppID(rawValue: app.bundleIdentifier ?? app.appName),
                    pid: pid,
                    bundleIdentifier: app.bundleIdentifier,
                    title: app.appName,
                    bounds: nil,
                    status: app.isHidden ? .hidden : .inactive,
                    isOnDesktop: pid == frontmostPID,
                    groupID: id.rawValue,  // 兜底卡自成一组，永不并入别人
                    displayUUID: app.lastWindowDisplayUUID
                )
                orderedWindowIDs.append(id)
            } else {
                // 单座位模型：一个座位 = 一个物理窗口 = 一张卡。卡片稳定身份 = 座位 token（不随
                // 当前标签 cgID 变）；动作落点 = 当前 activeCgID。可见性直接用座位状态（当前标签
                // 离开 AX 即被新标签顶替，不会留陈旧 min；真最小化座位标 isMinimized）。
                for cgID in app.windowOrder {
                    guard let seat = app.windowsByID[cgID] else { continue }
                    let id = WindowID(rawValue: "cgw-\(cgID)")
                    windows[id] = WindowRecord(
                        id: id,
                        appID: AppID(rawValue: app.bundleIdentifier ?? app.appName),
                        pid: pid,
                        bundleIdentifier: app.bundleIdentifier,
                        title: seat.title,
                        bounds: seat.bounds,
                        status: windowStatus(
                            isHidden: app.isHidden,
                            isMinimized: seat.isMinimized,
                            isFocused: seat.isFocused,
                            pid: pid,
                            frontmostPID: frontmostPID
                        ),
                        cgWindowID: cgID,
                        isOnDesktop: !seat.isMinimized && !app.isHidden,
                        groupID: seat.token,
                        displayUUID: seat.displayUUID
                    )
                    orderedWindowIDs.append(id)
                }
            }
        }

        let next = DockSnapshot(windows: windows, orderedWindowIDs: orderedWindowIDs)
        if next == snapshot {
            updateOnScreenWindowIDs(onScreen)
        } else {
            lastOnScreenCGIDs = onScreen
            snapshot = next
        }
    }

    private func windowStatus(
        isHidden: Bool,
        isMinimized: Bool,
        isFocused: Bool,
        pid: pid_t,
        frontmostPID: pid_t?
    ) -> WindowStatus {
        if isHidden { return .hidden }
        if isMinimized { return .minimized }
        if isFocused && pid == frontmostPID { return .active }
        return .inactive
    }

    private func isRegularNonSelf(_ app: NSRunningApplication) -> Bool {
        return app.activationPolicy == .regular
            && app.bundleIdentifier != DockWindowEligibilityPolicy.selfBundleIdentifier
    }

    #if DEBUG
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

    // MARK: - Deterministic inventory fixtures

    func installFixtureForTesting(_ app: AppEntry) {
        apps[app.pid] = app
        if !appOrder.contains(app.pid) { appOrder.append(app.pid) }
        mutationGenerations[app.pid, default: 0] &+= 1
    }

    func fixtureAppForTesting(pid: pid_t) -> AppEntry? {
        apps[pid]
    }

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

    /// CG 复用门控的缓存状态（fresh 落地后非 nil）。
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
