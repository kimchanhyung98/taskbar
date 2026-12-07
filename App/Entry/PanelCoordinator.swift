import AppKit
import Combine
import SwiftUI
import os

@MainActor
final class PanelCoordinator: NSObject {
    static let panelLevelOverride = DebugSwitch.panelLevel.value().flatMap(Int.init).map {
        NSWindow.Level(rawValue: $0)
    }

    let startMenu = StartMenuPanelController()
    let previewSession: WindowPreviewSession
    weak var windowPreviewPanel: WindowPreviewPanel?
    var windowPreviewSnapshotObservation: AnyCancellable?
    let dragController: DragController
    let runtime: AppRuntime
    let drawerStore: DrawerStore
    let badgeStore: BadgeStore
    let stripOrderStore: StripOrderStore
    let settingsStore: AppSettingsStore
    let keptAppStore: KeptAppStore
    let runningApplicationStore: RunningApplicationStore
    let startMenuCatalog: StartMenuCatalog
    let recentAppStore: RecentAppStore

    var onRequestTaskbarMenu: ((NSEvent, NSView) -> Void)?
    var dockPanel: NSPanel?
    var dockContentHost: ManualPanelHost?
    var isSuspendedForPermissionLoss = false
    var windowTitleTooltipPanel: NSPanel?
    var windowTitleTooltipRequest: WindowTitleTooltipRequest?
    var windowTitleTooltipSuppressedChipID: String?
    var windowTitleTooltipLingerTimer: Timer?
    var windowTitleTooltipWatchdog: Timer?
    var windowTitleTooltipLocalMonitor: Any?
    var windowTitleTooltipGlobalMonitor: Any?
    var windowTitleTooltipHosting: NSHostingView<WindowTitleTooltipView>?
    var windowTitleTooltipHost: ManualPanelHost?

    var subscriptions = Set<AnyCancellable>()
    var liftContextPanelHeightOverride: DockPanelHeight?
    let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "dock-panel")
    let fullscreenIntentLogger = Logger(
        subsystem: TaskbarIdentity.bundleID,
        category: "FullscreenIntent"
    )
    var fullscreenReconcileTimer: Timer?
    var workspaceObserverTokens: [NSObjectProtocol] = []

    var fullscreenIntentRoutingEnabled = false
    var fullscreenIntentTimeoutTimer: Timer?
    var fullscreenIntentGeneration: UInt64 = 0
    var fullscreenIntentTransaction: FullscreenIntentTransaction?
    var fullscreenProbeGeneration: UInt64 = 0
    var fullscreenDisplay = FullscreenPanelDisplayTracker()
    var fullscreenSpaceHoldGeneration: UInt64 = 0
    var fullscreenSpaceHold: FullscreenSpaceHold?
    var fullscreenSpaceHoldTimer: Timer?
    /// 화면 크기로 전체 화면을 판정한 창을 감시. DOCK_OVERLAY_WINDOW_WATCH=0이면 5초 재확인만 사용.
    static let overlayWindowWatchEnabled =
        DebugSwitch.overlayWindowWatch.isEnabled(in: ProcessInfo.processInfo.environment)
    var overlayWindowWatchTimer: Timer?
    var overlayWindowWatchID: CGWindowID?

    // Space 전환과 개별 창의 전체 화면 요청은 같은 숨김 상태를 공유.
    var fullscreenSpaceIntentGeneration: UInt64?
    var fullscreenSpaceIntentTimer: Timer?
    var fullscreenSpaceIntentVerdictTimer: Timer?

    var lastHideWasForFullscreen = false

    static let spaceMembershipRepairEnabled =
        DebugSwitch.spaceMembershipRepair.isEnabled(in: ProcessInfo.processInfo.environment)
    var spaceMembershipRepairInFlight = false
    var lastActiveApplicationPID: pid_t?
    var visibilityState = PanelVisibilityState()
    var panelsAreVisible = true
    var diagnosticFullscreenSource = "not recorded"
    var diagnosticFullscreenVerdict: Bool?
    var edgeIdleHideTimer: Timer?
    var edgeWakeTimer: Timer?
    var edgeWakeTargetScreen: NSScreen?
    var edgeWakeRequiresHotZone = true

    var onHoverMonitorsNeedReconcile: (() -> Void)?

    var onPanelScreenChanged: (() -> Void)?

    var onLogicalVisibilityChanged: ((Bool) -> Void)?

    var onAccessoryWillOpen: ((PanelCoordinator, AccessoryKind) -> Void)?

    enum AccessoryKind { case startMenu, tooltip }

    let unitPlacement: TaskbarUnitPlacement

    let overlaySpaceHost: OverlaySpaceHost?

    let stripSurfaceID = "strip-" + UUID().uuidString
    let displayTopologyStore: DisplayTopologyStore

    var fixedUnitDisplayUUID: String? {
        if case .fixed(let uuid) = unitPlacement { return uuid }
        return nil
    }

    init(
        placement: TaskbarUnitPlacement,
        previewSession: WindowPreviewSession,
        dragController: DragController,
        overlaySpaceHost: OverlaySpaceHost?,
        runtime: AppRuntime,
        drawerStore: DrawerStore,
        badgeStore: BadgeStore,
        stripOrderStore: StripOrderStore,
        settingsStore: AppSettingsStore,
        keptAppStore: KeptAppStore,
        runningApplicationStore: RunningApplicationStore,
        startMenuCatalog: StartMenuCatalog,
        recentAppStore: RecentAppStore,
        displayTopologyStore: DisplayTopologyStore
    ) {
        self.unitPlacement = placement
        self.previewSession = previewSession
        self.dragController = dragController
        self.overlaySpaceHost = overlaySpaceHost
        self.runtime = runtime
        self.drawerStore = drawerStore
        self.badgeStore = badgeStore
        self.stripOrderStore = stripOrderStore
        self.settingsStore = settingsStore
        self.keptAppStore = keptAppStore
        self.runningApplicationStore = runningApplicationStore
        self.startMenuCatalog = startMenuCatalog
        self.recentAppStore = recentAppStore
        self.displayTopologyStore = displayTopologyStore
        super.init()
    }

    /// 패널을 생성한 화면의 전체 화면 여부를 먼저 확인한 뒤 바를 표시.
    func start() {
        setupDockPanel()
        subscribeSettings()
        setupFullscreenMonitor()
        refreshFullscreenForPanelDisplay()
        if visibilityState.isVisible { dockPanel?.orderFrontRegardless() }
        pinResidentPanelsIfNeeded()
        if Self.hoverVerboseLogging { logScreenMap() }
    }

    deinit {
        fullscreenReconcileTimer?.invalidate()
        fullscreenIntentTimeoutTimer?.invalidate()
        fullscreenSpaceHoldTimer?.invalidate()
        overlayWindowWatchTimer?.invalidate()
        fullscreenSpaceIntentTimer?.invalidate()
        fullscreenSpaceIntentVerdictTimer?.invalidate()
        MainActor.assumeIsolated { dismissWindowTitleTooltip() }
        hoverSwitchTimer?.invalidate()
        edgeIdleHideTimer?.invalidate()
        edgeWakeTimer?.invalidate()
        for token in workspaceObserverTokens { NSWorkspace.shared.notificationCenter.removeObserver(token) }
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    /// 권한 상실이나 화면 제거 시 구독·입력 예측·부속 창·호스팅 뷰를 순서대로 해제.
    func tearDown() {
        guard !isSuspendedForPermissionLoss else { return }
        isSuspendedForPermissionLoss = true
        subscriptions.removeAll()
        DiagnosticVisibilityRecorder.shared.remove(unit: stripSurfaceID)
        fullscreenIntentRoutingEnabled = false
        if let transaction = fullscreenIntentTransaction {
            cancelFullscreenIntent(generation: transaction.generation, reason: "teardown")
        }
        fullscreenIntentTimeoutTimer?.invalidate()
        fullscreenSpaceHoldTimer?.invalidate()
        fullscreenSpaceHold = nil
        endOverlayWindowWatch()
        clearFullscreenSpaceArrowIntent()
        cancelHoverSwitch()
        cancelEdgeWake()
        edgeIdleHideTimer?.invalidate()
        closeStartMenu()
        dismissWindowTitleTooltip()
        windowTitleTooltipHosting = nil
        windowTitleTooltipHost = nil
        windowTitleTooltipPanel?.close()
        windowTitleTooltipPanel = nil
        dockContentHost = nil
        dockPanel?.contentView = nil
        dockPanel?.orderOut(nil)
        dockPanel?.close()
        dockPanel = nil
    }

    var currentScreen: NSScreen? {
        dockPanel.flatMap { panelCurrentScreen(panel: $0) }
    }

    var isLogicallyVisible: Bool { panelsAreVisible }

    /// 상시 표시 상태의 바만 같은 화면에 있는 앱 창의 겹침 방지 대상으로 제공.
    func windowLiftAvoidanceContext() -> WindowLiftAvoidanceContext? {
        guard !settingsStore.edgeAutoHideEnabled,
            visibilityState.isVisible,
            panelsAreVisible,
            let screen = currentScreen
        else {
            return nil
        }

        let primaryScreenHeight = Self.quartzPrimaryScreenHeight
        let geometry = WindowLiftAvoidance.Geometry(
            screenFrame: screen.frame,
            visibleFrame: screen.visibleFrame,
            // 높이 슬라이더를 드래그하는 동안에는 편집 시작 높이를 유지해 반복적인 창 복원과 재조정 방지.
            taskbarTop: PanelGeometry.dockTargetFrame(
                on: Self.screenGeometry(screen),
                height: liftContextPanelHeightOverride ?? settingsStore.dockPanelHeight
            ).maxY
        )
        return WindowLiftAvoidanceContext(
            geometry: geometry,
            screenCGFrame: Self.toCGRect(screen),
            visibleCGFrame: WindowLiftAvoidance.quartzFrame(
                fromAppKit: screen.visibleFrame,
                primaryScreenHeight: primaryScreenHeight
            ),
            primaryScreenHeight: primaryScreenHeight
        )
    }

    /// 모든 Space에 유지할 상주 창. 부속 패널은 열릴 때 등록.
    var allSpacesPanels: [NSPanel] {
        [dockPanel].compactMap { $0 }
    }

    /// 바의 중심·겹친 영역 순으로 연결 화면을 찾고 연결 화면이 없으면 nil 반환.
    func panelCurrentScreen(panel: NSPanel) -> NSScreen? {
        PanelGeometry.screen(
            forPanel: panel.frame,
            screens: NSScreen.screens,
            activeScreen: NSScreen.main,
            frame: \.frame
        )
    }

    // 왼쪽 아래 원점인 AppKit 화면 프레임을 주 화면 왼쪽 위가 원점인 Quartz 좌표로 변환.
    static func toCGRect(_ screen: NSScreen) -> CGRect {
        let f = screen.frame
        return CGRect(
            x: f.minX,
            y: quartzPrimaryScreenHeight - f.maxY,
            width: f.width,
            height: f.height
        )
    }

    /// Quartz 좌표의 기준 높이는 키 창을 따르는 NSScreen.main 대신 메뉴 막대가 있는 첫 번째 화면에서 계산.
    private static var quartzPrimaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.maxY ?? NSScreen.main?.frame.maxY ?? 0
    }

    static let slsVerdictEnabled = DebugSwitch.fullscreenSlsVerdict.isEnabled(in: ProcessInfo.processInfo.environment)

    // MARK: - 호버 전환 진단

    let hoverLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "HoverSwitch")
    static let hoverHotZone: CGFloat = 4.0
    static let hoverSwitchDwell: TimeInterval = 0.35
    static let hoverVerboseLogging = false

    static let edgeHoverTraceEnabled = DebugSwitch.edgehoverTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    var hoverLastScreenIndex: Int? = nil
    var hoverLastInHotZone: Bool? = nil
    var hoverSwitchTimer: Timer?
    var hoverSwitchTargetScreen: NSScreen? = nil

    var hoverScreenSwitchingEnabled: Bool {
        switch unitPlacement {
        case .followSettings: return settingsStore.taskbarScreenPlacement.allowsHoverScreenSwitching
        case .fixed: return false
        }
    }

}
