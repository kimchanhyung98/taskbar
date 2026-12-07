import AppKit
import SwiftUI

extension PanelCoordinator {
    /// 배치할 화면이 있을 때만 바를 만들고 창 크기는 패널이, 콘텐츠 배치는 호스팅 뷰가 관리.
    func setupDockPanel() {
        guard let screen = resolvedPlacementScreen() ?? NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = PanelGeometry.dockTargetFrame(
            on: Self.screenGeometry(screen),
            height: settingsStore.dockPanelHeight
        )
        let panel = makeFloatingPanel(contentRect: frame)
        configurePanel(panel, backgroundColor: .clear, appliesLevelOverride: true)
        panel.isReleasedWhenClosed = false
        let strip = DockStripView(
            stripSurfaceID: stripSurfaceID,
            displayUUID: fixedUnitDisplayUUID,
            onToggleStartMenu: { [weak self] in self?.toggleStartMenu() },
            onStartButtonCreated: { [weak self] in self?.startMenu.startButtonView = $0 },
            onWindowTitleTooltipEvent: { [weak self] event in self?.handleWindowTitleTooltipEvent(event) },
            onRequestTaskbarMenu: { [weak self] event, view in self?.onRequestTaskbarMenu?(event, view) }
        )
        .environmentObject(runtime)
        .environmentObject(keptAppStore)
        .environmentObject(stripOrderStore)
        .environmentObject(badgeStore)
        .environmentObject(runningApplicationStore)
        .environmentObject(settingsStore)
        .environmentObject(displayTopologyStore)
        .environmentObject(dragController)
        .onHover { [weak self] inside in
            if inside { self?.restoreBarArrow() }
        }
        dockContentHost = ManualPanelHost(contentView: NSHostingView(rootView: strip), in: panel)
        dockPanel = panel
        if HoverTrace.widthProbesEnabled {
            HoverTrace.width("panel:" + stripSurfaceID, panel.frame.width)
        }
    }

    /// 맨 앞의 바 위에 있고 버튼 입력이나 드래그가 진행되지 않을 때만 화살표 커서 복원.
    private func restoreBarArrow() {
        guard DebugSwitch.barArrowCursor.isEnabled(in: ProcessInfo.processInfo.environment) else { return }
        let point = NSEvent.mouseLocation
        let decision = BarArrowCursorDecision.evaluate(
            frontmostWindowNumber: NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: 0),
            dockWindowNumber: dockPanel?.windowNumber,
            panelVisible: dockPanel?.isVisible == true,
            pointInContent: dockPanel?.frame.contains(point) == true,
            pressedMouseButtons: NSEvent.pressedMouseButtons,
            hasDraggingPayload: dragController.draggingPayload != nil,
            isSuspendedForPermissionLoss: isSuspendedForPermissionLoss
        )
        HoverTrace.barArrowCursor(surface: stripSurfaceID, decision: decision.rawValue)
        if decision == .allow { SystemArrowCursor.restore() }
    }

    /// 다른 앱의 포커스를 빼앗지 않는 테두리 없는 보조 패널 생성.
    func makeFloatingPanel(contentRect: NSRect) -> NonConstrainingPanel {
        NonConstrainingPanel(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
    }

    /// 비활성 상태에서도 모든 Space에 보이도록 공통 속성을 적용하고 필요할 때만 레벨 재정의.
    func configurePanel(_ panel: NSPanel, backgroundColor: NSColor, appliesLevelOverride: Bool) {
        panel.level = .floating
        panel.collectionBehavior = PanelCollectionBehavior.standard
        panel.isFloatingPanel = true
        if appliesLevelOverride, let level = Self.panelLevelOverride { panel.level = level }
        panel.isMovable = false
        panel.isOpaque = false
        panel.backgroundColor = backgroundColor
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
    }
}
