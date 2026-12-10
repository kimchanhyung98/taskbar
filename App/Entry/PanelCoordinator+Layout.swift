import AppKit
import Combine

extension PanelCoordinator {
    /// 모드·높이·시작 메뉴 배율과 드래그 상태를 구독해 해당 패널의 배치와 숨김을 갱신.
    func subscribeSettings() {
        let surfaceChanges = settingsStore.$usesGlassBackground.combineLatest(settingsStore.$theme)
            .dropFirst().map { _ in () }
        surfaceChanges.merge(
            with: NSWorkspace.shared.notificationCenter.publisher(
                for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification
            )
            .map { _ in () }
        )
        .receive(on: DispatchQueue.main)
        .sink { [weak self] in
            guard let self else { return }
            self.windowPreviewPanel?.updateSurface(
                theme: self.settingsStore.theme,
                usesGlass: self.settingsStore.usesGlassBackground
            )
        }.store(in: &subscriptions)
        settingsStore.$windowPreviewsEnabled.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] enabled in
                guard let self, !enabled, self.previewSession.isActive(surfaceID: self.stripSurfaceID) else { return }
                self.dismissWindowTitleTooltip()
            }.store(in: &subscriptions)
        settingsStore.$windowPreviewLayout.removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.dismissWindowTitleTooltip() }
            .store(in: &subscriptions)
        settingsStore.$edgeAutoHideDelay.removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.cancelEdgeWake()
                self?.reconcilePanelVisibility()
                self?.onHoverMonitorsNeedReconcile?()
            }.store(in: &subscriptions)
        settingsStore.$taskbarScreenPlacement.removeDuplicates().dropFirst()
            .filter { [weak settingsStore] _ in settingsStore?.isApplyingThemeLayout == false }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.screenParametersChanged()
                self?.onHoverMonitorsNeedReconcile?()
            }.store(in: &subscriptions)
        dragController.$draggingPayload.map { $0 != nil }.removeDuplicates()
            .sink { [weak self] active in
                if active { self?.dismissWindowTitleTooltip(suppressCurrentUntilExit: true) }
                self?.setAutoHideInhibitor(.dragging, active: active)
            }.store(in: &subscriptions)
        settingsStore.$startMenuScale.removeDuplicates()
            .combineLatest(settingsStore.$theme.removeDuplicates(), settingsStore.$taskbarAlignment.removeDuplicates())
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.layoutStartMenu() }
            .store(in: &subscriptions)
        settingsStore.$dockPanelHeight.removeDuplicates().dropFirst()
            .filter { [weak settingsStore] _ in settingsStore?.isApplyingThemeLayout == false }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.commitLayoutChange() }
            .store(in: &subscriptions)
    }

    /// 바 높이를 편집하는 동안 창 회피는 편집 시작 시점 높이를 사용.
    func beginLayoutChange(_ kind: TaskbarLayoutKind) {
        if kind == .height { liftContextPanelHeightOverride = settingsStore.dockPanelHeight }
        dragController.cancelDrag()
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
    }

    func endLayoutChange() {
        liftContextPanelHeightOverride = nil
    }

    /// 설정이 지정한 화면을 우선 사용하고 포인터 모드에서는 현재 패널 화면을 유지.
    func commitLayoutChange() {
        guard let screen = resolvedPlacementScreen() ?? currentScreen else { return }
        layoutPanels(on: screen)
    }

    /// 화면의 전체 폭에 바를 맞춘 뒤 전체 화면 판정과 열린 시작 메뉴 위치도 갱신.
    func layoutPanels(on screen: NSScreen) {
        guard let dock = dockPanel else { return }
        let frame = PanelGeometry.dockTargetFrame(
            on: Self.screenGeometry(screen),
            height: settingsStore.dockPanelHeight
        )
        if dock.frame != frame {
            dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
            dock.setFrame(frame, display: true)
            if HoverTrace.widthProbesEnabled {
                HoverTrace.width("panel:" + stripSurfaceID, dock.frame.width)
            }
            onPanelScreenChanged?()
        }
        refreshFullscreenForPanelDisplay()
        layoutStartMenu()
    }

    /// 이전 화면에서 예약한 이동·깨우기를 취소하고 연결된 화면을 기준으로 배치 재계산.
    func screenParametersChanged() {
        cancelHoverSwitch()
        cancelEdgeWake()
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        commitLayoutChange()
        cancelFullscreenIntentIfContextChanged()
        reconcilePanelVisibility()
    }

    static func screenGeometry(_ screen: NSScreen) -> PanelScreenGeometry {
        PanelScreenGeometry(
            frame: screen.frame,
            visibleFrame: screen.visibleFrame,
            safeAreaTop: screen.safeAreaInsets.top
        )
    }
}
