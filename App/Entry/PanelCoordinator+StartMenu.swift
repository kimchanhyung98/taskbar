import AppKit
import Combine
import SwiftUI

struct StartMenuButton: View {
    @ObservedObject var settings: AppSettingsStore
    let usesLiquidGlass: Bool
    let action: () -> Void
    let menu: (NSEvent, NSView) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let scale = settings.dockPanelHeight.scale
        let theme = DockThemeTokens.resolved(for: colorScheme)
        Button(action: action) {
            ZStack {
                DockPanelBackdrop(
                    theme: theme,
                    cornerRadius: DockShape.panelCornerRadius * scale,
                    usesLiquidGlass: usesLiquidGlass,
                    matchesDockRefraction: true
                )
                Image("MenuBarIcon").renderingMode(.template).resizable().scaledToFit()
                    .frame(width: 24 * scale, height: 24 * scale)
            }
            .frame(
                width: settings.dockPanelHeight.metrics.capsuleWidth,
                height: settings.dockPanelHeight.metrics.capsuleWidth
            )
            .dockPanelRim(
                cornerRadius: DockShape.panelCornerRadius * scale,
                style: theme.panelRimStyle,
                lineWidth: theme.panelRimLineWidth,
                usesLiquidGlass: usesLiquidGlass
            )
            .padding(PanelCoordinator.shadowPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(String(localized: "Start Menu"))
        .accessibilityLabel(Text(String(localized: "Start Menu")))
        .overlay(NativeMenuHost(popUpHandler: menu))
    }
}

private final class StartMenuPanel: NonConstrainingPanel {
    override var canBecomeKey: Bool { true }
    var cancel: ((Bool) -> Void)?
    /// 한글 등 입력기의 조합 상태를 전달해 Escape로 메뉴가 성급히 닫히지 않도록 처리.
    override func cancelOperation(_ sender: Any?) {
        cancel?((firstResponder as? NSTextView)?.hasMarkedText() == true)
    }
}

@MainActor
final class StartMenuPanelController {
    private(set) var panel: NSPanel?
    weak var startButtonPanel: NSPanel?
    var isOpen: Bool { panel?.isVisible == true }

    private var localMonitor: Any?
    private var globalMonitor: Any?

    /// 시작 메뉴만 키 창으로 표시하고 앱 안팎의 클릭을 구분해 닫기 요청 전달.
    func show(
        content: StartMenuView,
        frame: CGRect,
        configure: (NSPanel) -> Void,
        dismiss: @escaping () -> Void
    ) {
        let panel = StartMenuPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.cancel = { [search = content.search] marked in
            search.cancel(hasMarkedText: marked, dismiss: dismiss)
        }
        panel.becomesKeyOnlyIfNeeded = false
        panel.isReleasedWhenClosed = false
        configure(panel)
        self.panel = panel
        _ = ManualPanelHost(contentView: NSHostingView(rootView: content), in: panel)
        panel.setFrame(frame, display: false)
        panel.makeKeyAndOrderFront(nil)

        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self, weak panel] event in
            guard let self, let panel else { return event }
            // 시작 버튼의 기본 클릭은 버튼 자체가 토글하므로 같은 클릭으로 두 번 닫거나 열지 않도록 제외.
            if StartMenuInteraction.closesOnClick(
                insideMenu: event.window === panel,
                onStartButton: event.window === self.startButtonPanel,
                primaryClick: event.type == .leftMouseDown && !event.modifierFlags.contains(.control)
            ) {
                dismiss()
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: clicks) { _ in dismiss() }
    }

    /// 닫힌 메뉴에 클릭 콜백이 남지 않도록 두 관찰자와 호스팅 콘텐츠부터 해제.
    func close() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel?.close()
        panel = nil
    }
}

extension PanelCoordinator {
    /// 열릴 화면을 확인한 뒤 카탈로그를 갱신하고 이 패널의 자동 숨김을 보류.
    func toggleStartMenu() {
        if startMenu.isOpen {
            closeStartMenu()
            return
        }
        guard !isSuspendedForPermissionLoss, let bar = dockPanel, let frame = startMenuFrame(bar) else { return }
        startMenuCatalog.refresh()
        onAccessoryWillOpen?(self, .startMenu)
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        setAutoHideInhibitor(.startMenu, active: true)
        let dismiss: () -> Void = { [weak self] in self?.closeStartMenu() }
        let root = StartMenuView(
            catalog: startMenuCatalog,
            recent: recentAppStore,
            pins: drawerStore,
            taskbarPins: keptAppStore,
            settings: settingsStore,
            search: StartMenuSearch(),
            onOpen: { [weak self] in self?.openStartMenuApp($0) },
            onClose: dismiss
        )
        startMenu.startButtonPanel = capsulePanel
        startMenu.show(
            content: root,
            frame: frame,
            configure: {
                configurePanel($0, backgroundColor: .clear, appliesLevelOverride: true)
            },
            dismiss: dismiss
        )
        if let panel = startMenu.panel { pinOverlappingPanelIfNeeded(panel) }
    }

    private func openStartMenuApp(_ selected: StartMenuApp) {
        if runtime.openApplication(selected.bundleID, preferredURL: selected.url) {
            closeStartMenu()
        }
    }

    /// 현재 작업표시줄 위의 화면 가용 영역에 시작 메뉴를 배치.
    private func startMenuFrame(_ bar: NSPanel) -> CGRect? {
        let screen = panelCurrentScreen(panel: bar)
        return StartMenuInteraction.frame(
            bar: (lastDockTargetFrame == .zero ? bar.frame : lastDockTargetFrame)
                .insetBy(dx: Self.shadowPadding, dy: Self.shadowPadding),
            visibleScreen: screen.visibleFrame
        )
    }

    func layoutStartMenu() {
        guard let bar = dockPanel, let panel = startMenu.panel, let frame = startMenuFrame(bar) else { return }
        panel.setFrame(frame, display: true)
    }

    /// 메뉴 닫기와 해당 패널의 자동 숨김 억제 해제를 함께 처리.
    func closeStartMenu() {
        guard startMenu.panel != nil else { return }
        startMenu.close()
        setAutoHideInhibitor(.startMenu, active: false)
    }

    func subscribeDragInhibitor() {
        dragInhibitorSubscription = dragController.$draggingPayload
            .map { $0 != nil }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] dragging in
                if dragging { self?.dismissWindowTitleTooltip(suppressCurrentUntilExit: true) }
                self?.setAutoHideInhibitor(.dragging, active: dragging)
            }
    }
}
