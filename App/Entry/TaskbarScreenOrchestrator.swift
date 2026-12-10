import AppKit
import Combine
import Foundation
import os

extension WindowPreviewCapture.Source: WindowPreviewSource {}

/// 화면 배치 설정에 맞춰 작업표시줄 단위를 생성하고 제거. 포인터·전체 화면 입력 관찰과 배지 폴링은 프로세스에서 공유.
/// 화면 좌표는 각 패널에서 다시 조회해 디스플레이 변경을 반영.
@MainActor
final class TaskbarScreenOrchestrator: NSObject, WindowLiftAvoidanceHost {
    struct Unit {
        /// 설정을 따르는 단일 작업표시줄이면 nil, 화면별 작업표시줄이면 고정된 화면의 UUID.
        let key: String?
        let coordinator: PanelCoordinator
    }

    private(set) var units: [Unit] = []
    let dragController: DragController
    /// 모든 작업표시줄이 공유하는 전용 Space.
    let overlaySpaceHost = OverlaySpaceHost.make()

    private let runtime: AppRuntime
    private let drawerStore: DrawerStore
    private let badgeStore: BadgeStore
    private let stripOrderStore: StripOrderStore
    private let startMenuCatalog: StartMenuCatalog
    private let recentAppStore: RecentAppStore
    private let settingsStore: AppSettingsStore
    private lazy var previewPanel = WindowPreviewPanel()
    private lazy var previewSession: WindowPreviewSession = WindowPreviewSession(
        isEnabled: { [weak self] in self?.settingsStore.windowPreviewsEnabled == true },
        isPermitted: { await WindowPreviewCapture.hasPermission() },
        isCurrent: { [weak self] request in
            self?.previewUnit(request.surfaceID)?.isWindowPreviewCurrent(request.tooltip) == true
        },
        groupTargets: { [weak self] request in
            guard let self, self.settingsStore.windowPreviewLayout == .horizontal,
                let target = request.tooltip.previewTarget,
                let screen = self.previewUnit(request.surfaceID)?.currentScreen
            else { return [] }
            return WindowPreviewPanel.visibleMembers(
                request.tooltip.groupMembers,
                selected: target,
                layout: .horizontal,
                width: screen.visibleFrame.width
            ).map(\.target)
        },
        isMemberCurrent: { [weak self] target in self?.runtime.isPreviewTargetCurrent(target) == true },
        makeSource: { request in
            guard let target = request.tooltip.previewTarget, let windowID = target.cgWindowID else { return nil }
            return WindowPreviewCapture.Source(
                ownerPID: target.pid,
                windowID: windowID,
                scale: request.scale
            )
        },
        onPresent: { [weak self] request, image, validation in
            guard let self, let unit = self.previewUnit(request.surfaceID) else { return }
            unit.presentWindowPreview(
                request.tooltip,
                image: image,
                groupImages: self.previewSession.groupImages,
                panel: self.previewPanel,
                validation: validation
            )
        },
        onDismiss: { [weak self] surfaceID in self?.previewUnit(surfaceID)?.clearWindowPreviewPresentation() },
        onHoldChanged: { [weak self] surfaceID, active in
            self?.previewUnit(surfaceID)?.setAutoHideInhibitor(.windowPreview, active: active)
        }
    )

    private func previewUnit(_ surfaceID: String) -> PanelCoordinator? {
        units.first { $0.coordinator.stripSurfaceID == surfaceID }?.coordinator
    }
    private let keptAppStore: KeptAppStore
    private let runningApplicationStore: RunningApplicationStore
    private let displayTopologyStore: DisplayTopologyStore
    private let topologySnapshotProvider: @MainActor () -> ScreenTopologySnapshot
    private let seedRetryScheduler: TaskbarPerDisplaySeedController.ScheduleAfter
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "taskbar-screens")

    var onRequestTaskbarMenu: ((NSEvent, NSView) -> Void)? {
        didSet { for unit in units { unit.coordinator.onRequestTaskbarMenu = onRequestTaskbarMenu } }
    }

    private var started = false
    private var isSuspended = false
    private var placementSubscription: AnyCancellable?
    private var fullscreenIntentEnabledSubscription: AnyCancellable?
    private var fullscreenIntentMonitor: FullscreenIntentMonitor?
    private var perDisplaySeedController: TaskbarPerDisplaySeedController?
    let layoutSession = TaskbarLayoutSession()
    private weak var layoutWakeUnit: PanelCoordinator?

    // MARK: - 포인터 감시
    private var hoverLocalMouseMonitor: Any?
    private var hoverGlobalMouseMonitor: Any?
    private var hoverPollThrottle = HoverPollThrottle(minInterval: 1.0 / 30.0)
    /// 하위 메뉴 추적도 포함하는 깊이. 마지막 메뉴를 닫아야 관찰을 재개.
    private var menuTrackingDepth = 0
    /// 메뉴 추적 중에는 전역 이벤트 관찰을 멈추고 공통 실행 모드의 타이머로 가장자리 위치를 확인.
    private var menuTrackingPollTimer: Timer?
    private static let menuHoverSuspensionEnabled = DebugSwitch.menuHoverSuspend.isEnabled(
        in: ProcessInfo.processInfo.environment
    )
    /// 포인터 관찰과 처리 빈도 제한을 필요할 때만 적용.
    private static let hoverMonitorLeanEnabled = DebugSwitch.hoverMonitorLean.isEnabled(
        in: ProcessInfo.processInfo.environment
    )

    init(
        runtime: AppRuntime,
        drawerStore: DrawerStore,
        badgeStore: BadgeStore,
        stripOrderStore: StripOrderStore,
        startMenuCatalog: StartMenuCatalog,
        recentAppStore: RecentAppStore,
        settingsStore: AppSettingsStore,
        keptAppStore: KeptAppStore,
        runningApplicationStore: RunningApplicationStore,
        displayTopologyStore: DisplayTopologyStore,
        topologySnapshotProvider: @escaping @MainActor () -> ScreenTopologySnapshot = {
            DisplayIdentity.topologySnapshot()
        },
        seedRetryScheduler: @escaping TaskbarPerDisplaySeedController.ScheduleAfter = { delay, action in
            let item = DispatchWorkItem(block: action)
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            return item
        }
    ) {
        self.runtime = runtime
        self.drawerStore = drawerStore
        self.badgeStore = badgeStore
        self.stripOrderStore = stripOrderStore
        self.startMenuCatalog = startMenuCatalog
        self.recentAppStore = recentAppStore
        self.settingsStore = settingsStore
        self.keptAppStore = keptAppStore
        self.runningApplicationStore = runningApplicationStore
        self.displayTopologyStore = displayTopologyStore
        self.topologySnapshotProvider = topologySnapshotProvider
        self.seedRetryScheduler = seedRetryScheduler
        self.dragController = DragController()
        super.init()
        dragController.onCrossStripDrop = { [runtime] payload, displayUUID in
            runtime.handleCrossStripDrop(payload: payload, toDisplayUUID: displayUUID)
        }
        layoutSession.prepare = { [weak self] kind in
            for unit in self?.units ?? [] { unit.coordinator.beginLayoutChange(kind) }
        }
        layoutSession.commit = { [weak self] in
            for unit in self?.units ?? [] { unit.coordinator.commitLayoutChange() }
        }
        layoutSession.release = { [weak self] kind in
            guard let self else { return }
            self.layoutWakeUnit?.setAutoHideInhibitor(
                kind == .height ? .interactiveResize : .interactiveLabelWidth,
                active: false
            )
            self.layoutWakeUnit = nil
            for unit in self.units { unit.coordinator.endLayoutChange() }
        }
        settingsStore.layoutChangeHandler = { [weak self] kind, mutation in
            guard let self, !self.isSuspended else {
                mutation()
                return
            }
            // 드래그로 연 세션에만 숨김 억제 적용. 단일 변경으로 숨은 바를 깨우지 않음.
            self.layoutSession.change(kind, mutation: mutation)
        }
        settingsStore.themeLayoutHandler = { [weak self] apply in
            guard let self, self.started, !self.isSuspended else {
                apply()
                return
            }
            self.endLayoutSession()
            self.dragController.cancelDrag()
            for unit in self.units {
                unit.coordinator.closeStartMenu()
                unit.coordinator.dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
            }
            let previous = self.units
            apply()
            self.rebuildUnits(reason: "theme", snapshot: self.displayTopologyStore.latestSnapshot)
            // 새 패널에는 생성 시 배치가 적용되므로 재사용한 패널만 갱신.
            for unit in self.units where previous.contains(where: { $0.coordinator === unit.coordinator }) {
                unit.coordinator.screenParametersChanged()
            }
            self.reconcileHoverMouseMonitors()
        }
    }

    deinit {
        MainActor.assumeIsolated {
            layoutSession.end()
            perDisplaySeedController?.cancel()
            removeHoverMouseMonitorsOnly()
        }
        menuTrackingPollTimer?.invalidate()
        NotificationCenter.default.removeObserver(self)
    }

    /// 같은 초기 스냅샷으로 패널을 구성하고 배치 설정·화면 변경·입력 감시를 연결.
    func start() {
        guard !started else { return }
        started = true
        let seedController = makePerDisplaySeedController()
        perDisplaySeedController = seedController
        let snapshot = seedController.prepareForTopologyChange()
        rebuildUnits(reason: "start", snapshot: snapshot)
        observeMenuTracking()
        reconcileHoverMouseMonitors()
        reconcileFullscreenIntentMonitor()
        placementSubscription = settingsStore.$taskbarScreenPlacement
            .removeDuplicates()
            .dropFirst()
            .filter { [weak settingsStore] _ in settingsStore?.isApplyingThemeLayout == false }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.rebuildUnits(
                    reason: "placement",
                    snapshot: self.displayTopologyStore.latestSnapshot
                )
                self.reconcileHoverMouseMonitors()
            }
        fullscreenIntentEnabledSubscription = settingsStore.$fullscreenIntentEnabled
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.reconcileFullscreenIntentMonitor() }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(screenParametersChanged),
            name: NSApplication.didChangeScreenParametersNotification,
            object: nil
        )
    }

    /// 권한을 잃으면 모든 화면 단위와 공유 관찰자를 해제. 권한 복구 후 새 인스턴스가 다시 구성.
    func suspendAndRelease() {
        guard !isSuspended else { return }
        isSuspended = true
        endLayoutSession()
        // 패널을 해제하기 전에 진행 중인 드래그를 취소.
        dragController.cancelDrag()
        removeHoverMouseMonitors()
        stopMenuTrackingPoll()
        fullscreenIntentMonitor?.stop()
        fullscreenIntentMonitor = nil
        for unit in units {
            unit.coordinator.setFullscreenIntentRouting(enabled: false)
            unit.coordinator.tearDown()
        }
        units = []
        perDisplaySeedController?.cancel()
        perDisplaySeedController = nil
        placementSubscription = nil
        fullscreenIntentEnabledSubscription = nil
        NotificationCenter.default.removeObserver(self)
    }

    /// 열린 메뉴를 먼저 닫고, 없으면 포인터 화면의 패널 또는 첫 패널에서 열기.
    func toggleStartMenu() {
        if let openUnit = units.first(where: { $0.coordinator.startMenu.isOpen }) {
            openUnit.coordinator.closeStartMenu()
            return
        }
        (unitContainingMouse() ?? units.first)?.coordinator.toggleStartMenu()
    }

    func setTaskbarMenuOpen(_ open: Bool) {
        for unit in units { unit.coordinator.setTaskbarMenuOpen(open) }
    }

    // MARK: - 화면별 작업표시줄

    /// 화면 구성이나 배치 설정이 달라진 경우에만 작업표시줄을 다시 구성.
    private func rebuildUnits(reason: String, snapshot: ScreenTopologySnapshot) {
        guard started, !isSuspended else { return }
        endLayoutSession()
        let desired = TaskbarDisplaySet.desiredUnitKeys(
            placement: settingsStore.taskbarScreenPlacement,
            connectedKeys: snapshot.identifiedDisplayUUIDs,
            physicalDisplayCount: snapshot.physicalDisplayCount
        )
        let current = units.map(\.key)
        guard desired != current else { return }
        let desiredSet = Set(desired.map { $0 ?? "" })
        var survivors: [String?: Unit] = [:]
        for unit in units {
            if desiredSet.contains(unit.key ?? "") {
                survivors[unit.key] = unit
            } else {
                unit.coordinator.setFullscreenIntentRouting(enabled: false)
                unit.coordinator.tearDown()
            }
        }
        units = desired.map { key in survivors[key] ?? makeUnit(key: key) }
        logger.info("units rebuilt reason=\(reason, privacy: .public) count=\(self.units.count, privacy: .public)")
        pushPanelScreensToIntentMonitor()
        reconcileBadgeGate()
    }

    /// 패널별 UI 상태는 분리하고 앱·창 목록과 드래그 세션은 모든 패널이 공유.
    private func makeUnit(key: String?) -> Unit {
        let placement: TaskbarUnitPlacement = key.map { .fixed(displayUUID: $0) } ?? .followSettings
        let coordinator = PanelCoordinator(
            placement: placement,
            previewSession: previewSession,
            dragController: dragController,
            overlaySpaceHost: overlaySpaceHost,
            runtime: runtime,
            drawerStore: drawerStore,
            badgeStore: badgeStore,
            stripOrderStore: stripOrderStore,
            settingsStore: settingsStore,
            keptAppStore: keptAppStore,
            runningApplicationStore: runningApplicationStore,
            startMenuCatalog: startMenuCatalog,
            recentAppStore: recentAppStore,
            displayTopologyStore: displayTopologyStore
        )
        coordinator.onRequestTaskbarMenu = onRequestTaskbarMenu
        coordinator.onHoverMonitorsNeedReconcile = { [weak self] in self?.reconcileHoverMouseMonitors() }
        coordinator.onPanelScreenChanged = { [weak self] in self?.pushPanelScreensToIntentMonitor() }
        coordinator.onLogicalVisibilityChanged = { [weak self] _ in self?.reconcileBadgeGate() }
        coordinator.onAccessoryWillOpen = { [weak self] unit, kind in
            self?.closeAccessories(exceptFor: unit, opening: kind)
        }
        coordinator.start()
        coordinator.setFullscreenIntentRouting(enabled: fullscreenIntentMonitor != nil)
        return Unit(key: key, coordinator: coordinator)
    }

    // MARK: - 화면 간 레이아웃 편집

    /// 레이아웃 편집을 시작한 화면의 바만 깨워 다른 화면의 자동 숨김을 유지.
    @discardableResult
    func beginLayoutSession(_ kind: TaskbarLayoutKind) -> UInt64 {
        let token = layoutSession.begin(kind)
        let settingsScreen = NSApp.keyWindow?.screen
        let index = TaskbarLayoutSession.wakeUnitIndex(
            screenFrames: units.map { $0.coordinator.currentScreen?.frame },
            settingsScreen: settingsScreen?.frame,
            pointer: NSEvent.mouseLocation
        )
        let wakeUnit = index.map { units[$0].coordinator }
        layoutWakeUnit = wakeUnit
        wakeUnit?.setAutoHideInhibitor(kind == .height ? .interactiveResize : .interactiveLabelWidth, active: true)
        return token
    }

    func endLayoutSession(token: UInt64? = nil) {
        layoutSession.end(token: token)
    }

    private func unitContainingMouse() -> Unit? {
        let mouse = NSEvent.mouseLocation
        return units.first { $0.coordinator.currentScreen?.frame.contains(mouse) == true }
    }

    /// 화면 변경 알림마다 한 스냅샷으로 초기 설정과 패널 재배치 처리.
    @objc private func screenParametersChanged() {
        // 같은 스냅샷에서 화면 표·초기 배치·패널 집합을 차례로 갱신.
        // 초기 모드 선택이 끝나도 화면 재배치와 입력 감시는 계속 처리.
        let snapshot: ScreenTopologySnapshot
        if let seedController = perDisplaySeedController {
            snapshot = seedController.prepareForTopologyChange()
        } else {
            snapshot = topologySnapshotProvider()
            displayTopologyStore.apply(snapshot)
        }
        applyScreenChange(snapshot, reason: "screens")
    }

    /// 같은 화면 목록으로 패널 집합과 위치를 반영한 뒤 입력 감시 대상 갱신.
    private func applyScreenChange(_ snapshot: ScreenTopologySnapshot, reason: String) {
        dragController.cancelDrag()
        endLayoutSession()
        rebuildUnits(reason: reason, snapshot: snapshot)
        for unit in units { unit.coordinator.screenParametersChanged() }
        pushPanelScreensToIntentMonitor()
        reconcileHoverMouseMonitors()  // 화면 수 변경 후 포인터 관찰 필요성을 다시 판정.
    }

    /// 물리 화면은 연결됐지만 UUID가 아직 없으면 제한적으로 다시 조회해 패널 집합을 복구.
    private func makePerDisplaySeedController() -> TaskbarPerDisplaySeedController {
        TaskbarPerDisplaySeedController(
            snapshotProvider: topologySnapshotProvider,
            isSeedPending: { [weak settingsStore] in
                settingsStore?.taskbarPerDisplaySeedPending ?? false
            },
            hasStoredPlacementChoice: { [weak settingsStore] in
                settingsStore?.hasStoredTaskbarScreenChoice ?? true
            },
            applySnapshot: { [weak displayTopologyStore] snapshot in
                displayTopologyStore?.apply(snapshot)
            },
            applySeed: { [weak self, weak settingsStore] in
                settingsStore?.applyTaskbarPerDisplaySeed()
                self?.logger.info("seeded allScreensPerDisplay for first multi-display topology")
            },
            consumeWithoutSeeding: { [weak settingsStore] in
                settingsStore?.consumeTaskbarPerDisplaySeedIfPresent()
            },
            onRetrySnapshotChange: { [weak self] snapshot in
                self?.applyScreenChange(snapshot, reason: "screen-id-retry")
            },
            scheduleAfter: seedRetryScheduler
        )
    }

    /// 시작 메뉴를 열면 다른 화면의 시작 메뉴도 닫고, 툴팁은 한 화면에만 표시.
    private func closeAccessories(exceptFor unit: PanelCoordinator, opening kind: PanelCoordinator.AccessoryKind) {
        for other in units where other.coordinator !== unit {
            switch kind {
            case .startMenu:
                other.coordinator.closeStartMenu()
                other.coordinator.dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
            case .tooltip:
                other.coordinator.dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
            }
        }
    }

    /// 보이는 패널의 표면 ID로 배지 조회 대상을 제한.
    private func reconcileBadgeGate() {
        badgeStore.setVisibleSurfaces(
            Set(units.filter { $0.coordinator.isLogicallyVisible }.map { $0.coordinator.stripSurfaceID })
        )
    }

    // MARK: - 작업표시줄과 창 겹침 방지

    /// 화면별로 표시 중인 작업표시줄만 최대화 창 회피에 반영.
    func windowLiftAvoidanceContexts() -> [WindowLiftAvoidanceContext] {
        units.compactMap { $0.coordinator.windowLiftAvoidanceContext() }
    }

    // MARK: - 화면별 전체 화면 전환 예측

    /// 설정이 허용할 때만 공용 전체 화면 입력 감시를 만들고 요청을 대상 화면에 전달.
    private func reconcileFullscreenIntentMonitor() {
        let enabled = FullscreenIntentDecision.isEnabled(
            settingEnabled: settingsStore.fullscreenIntentEnabled,
            environment: ProcessInfo.processInfo.environment
        )
        guard enabled, !isSuspended else {
            fullscreenIntentMonitor?.stop()
            fullscreenIntentMonitor = nil
            for unit in units { unit.coordinator.setFullscreenIntentRouting(enabled: false) }
            return
        }
        guard fullscreenIntentMonitor == nil else { return }
        let monitor = FullscreenIntentMonitor(
            // 모든 화면에 요청을 전달하되 대상 화면의 작업표시줄만 숨김.
            onIntent: { [weak self] request in
                for unit in self?.units ?? [] { unit.coordinator.beginFullscreenIntent(request) }
            },
            // 화면별 Space는 해당 화면에만 전달하며, 공유 Space에서만 다른 패널로 대체.
            onSpaceSwitchIntent: { [weak self] direction, displayUUID in
                guard let self else { return }
                let target = TaskbarDisplaySet.spaceSwitchTarget(
                    for: displayUUID,
                    units: self.units,
                    separateSpaces: NSScreen.screensHaveSeparateSpaces,
                    unitDisplayUUID: {
                        $0.key ?? $0.coordinator.currentScreen.flatMap { DisplayIdentity.uuidString(for: $0) }
                    },
                    pointerUnit: self.unitContainingMouse()
                )
                target?.coordinator.beginFullscreenSpaceIntent(direction: direction)
            },
            onContextChange: { [weak self] change in
                for unit in self?.units ?? [] { unit.coordinator.handleFullscreenIntentContextChange(change) }
            }
        )
        fullscreenIntentMonitor = monitor
        monitor.updatePanelScreens(currentPanelScreenCGFrames)
        monitor.start()
        for unit in units { unit.coordinator.setFullscreenIntentRouting(enabled: true) }
    }

    /// CGRect의 Hashable 지원은 macOS 15 이상. 이전 지원 버전에서도 중복을 제거하도록 배열을 사용.
    private var currentPanelScreenCGFrames: [CGRect] {
        units.compactMap { $0.coordinator.currentPanelScreenCGFrame() }
            .reduce(into: [CGRect]()) { unique, frame in
                if !unique.contains(frame) { unique.append(frame) }
            }
    }

    private func pushPanelScreensToIntentMonitor() {
        fullscreenIntentMonitor?.updatePanelScreens(currentPanelScreenCGFrames)
    }

    // MARK: - 포인터 이동 처리

    /// 다중 화면 간 포인터 이동을 따라가거나 가장자리 자동 숨김이 활성화된 경우에만 이동을 관찰. 진단 추적은 항상 관찰.
    private var hoverMonitorsNeeded: Bool {
        guard Self.hoverMonitorLeanEnabled else { return true }
        return (NSScreen.screens.count > 1 && settingsStore.taskbarScreenPlacement.allowsHoverScreenSwitching)
            || settingsStore.edgeAutoHideEnabled
            || PanelCoordinator.edgeHoverTraceEnabled
    }

    /// 메뉴 추적 중에는 타이머에 처리를 맡기고 그 밖에는 현재 배치와 숨김 설정에 맞춰 관찰자 유지.
    private func reconcileHoverMouseMonitors() {
        guard started, !isSuspended else { return }
        guard menuTrackingDepth == 0 else { return }  // 메뉴 추적 중에는 타이머가 포인터 위치를 확인.
        if hoverMonitorsNeeded {
            installHoverMouseMonitors()
            pollAllUnits()
        } else {
            removeHoverMouseMonitors()
        }
    }

    /// 메뉴가 열리면 기준 패널을 유지하도록 숨김을 보류. 하위 메뉴도 같은 깊이 카운터에 포함.
    /// 메뉴 이벤트 전달이 지연되지 않도록 전역 마우스 관찰을 잠시 중단. 관찰 중단을 꺼도 숨김 보류는 적용.
    private func observeMenuTracking() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuTrackingDidBegin),
            name: NSMenu.didBeginTrackingNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(menuTrackingDidEnd),
            name: NSMenu.didEndTrackingNotification,
            object: nil
        )
    }

    /// 첫 메뉴가 열린 시점에만 모든 바의 자동 숨김을 보류하고 포인터 감시 방식을 전환.
    @objc private func menuTrackingDidBegin() {
        menuTrackingDepth += 1
        guard menuTrackingDepth == 1 else { return }
        setTaskbarMenuOpen(true)
        guard Self.menuHoverSuspensionEnabled else { return }
        removeHoverMouseMonitorsOnly()
        startMenuTrackingPollIfNeeded()
    }

    /// 중첩 메뉴가 모두 닫힌 뒤 자동 숨김 억제를 해제하고 포인터 감시 복원.
    @objc private func menuTrackingDidEnd() {
        menuTrackingDepth = max(0, menuTrackingDepth - 1)
        guard menuTrackingDepth == 0 else { return }
        setTaskbarMenuOpen(false)
        stopMenuTrackingPoll()
        // 메뉴가 닫힐 때 현재 위치를 다시 읽어 관찰 중단 중의 화면 이동을 반영.
        reconcileHoverMouseMonitors()
    }

    /// 메뉴 추적 중에도 가장자리 깨우기가 동작하도록 공통 실행 모드에서 위치를 확인.
    private func startMenuTrackingPollIfNeeded() {
        guard menuTrackingPollTimer == nil, started, !isSuspended, hoverMonitorsNeeded else { return }
        let timer = Timer(timeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pollAllUnits() }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuTrackingPollTimer = timer
    }

    private func stopMenuTrackingPoll() {
        menuTrackingPollTimer?.invalidate()
        menuTrackingPollTimer = nil
    }

    /// 앱 안팎의 마우스 이동과 버튼 드래그를 같은 공용 위치 확인 경로로 전달.
    private func installHoverMouseMonitors() {
        let events: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        // 관찰자를 등록한 메인 스레드가 콜백을 받으므로 이벤트마다 Task를 생성할 필요가 없음.
        if hoverLocalMouseMonitor == nil {
            hoverLocalMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: events) { [weak self] event in
                MainActor.assumeIsolated { self?.hoverPollEventArrived() }
                return event
            }
        }
        if hoverGlobalMouseMonitor == nil {
            hoverGlobalMouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: events) { [weak self] _ in
                MainActor.assumeIsolated { self?.hoverPollEventArrived() }
            }
        }
    }

    /// 초당 최대 30회 처리하고 마지막 위치도 한 번 확인해 가장자리 진입과 이탈을 놓치지 않음.
    private func hoverPollEventArrived() {
        guard Self.hoverMonitorLeanEnabled else {
            // 진단용 기존 경로에서는 이동 이벤트마다 메인 액터에서 처리.
            Task { @MainActor [weak self] in self?.pollAllUnits() }
            return
        }
        switch hoverPollThrottle.eventArrived(now: CACurrentMediaTime()) {
        case .run:
            pollAllUnits()
        case .scheduleTrailing(let after):
            DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.hoverPollThrottle.trailingFired(now: CACurrentMediaTime())
                    self.pollAllUnits()
                }
            }
        case .drop:
            break
        }
    }

    private func pollAllUnits() {
        for unit in units { unit.coordinator.pollMousePosition() }
    }

    /// 관찰자만 분리해 메뉴가 열린 동안 이미 대기 중인 가장자리 깨우기와 화면 전환을 보존.
    private func removeHoverMouseMonitorsOnly() {
        if let monitor = hoverLocalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            hoverLocalMouseMonitor = nil
        }
        if let monitor = hoverGlobalMouseMonitor {
            NSEvent.removeMonitor(monitor)
            hoverGlobalMouseMonitor = nil
        }
    }

    /// 포인터 추적이 불필요해지면 관찰자와 대기 중인 화면 전환·깨우기를 함께 해제.
    private func removeHoverMouseMonitors() {
        removeHoverMouseMonitorsOnly()
        hoverPollThrottle.reset()
        for unit in units {
            unit.coordinator.cancelHoverSwitch()
            unit.coordinator.cancelEdgeWake()
        }
    }
}
