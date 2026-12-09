import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let store: AppSettingsStore
    private let coordinator: SettingsCoordinator
    private let telemetry: TelemetryRecorder
    private let collectDiagnostics: (Bool, @escaping (String) -> Void) -> Void
    private let onShowDebugConsole: () -> Void
    private let onExportDebugSnapshot: () -> Void
    private var window: NSWindow?
    private var hostingView: NSHostingView<SettingsWindowView>?
    private let tabState = SettingsTabState()
    private var diagnosticsSession: DiagnosticsSession?
    private var hasPresented = false

    init(
        store: AppSettingsStore,
        coordinator: SettingsCoordinator,
        telemetry: TelemetryRecorder,
        collectDiagnostics: @escaping (Bool, @escaping (String) -> Void) -> Void,
        onShowDebugConsole: @escaping () -> Void = {},
        onExportDebugSnapshot: @escaping () -> Void = {}
    ) {
        self.store = store
        self.coordinator = coordinator
        self.telemetry = telemetry
        self.collectDiagnostics = collectDiagnostics
        self.onShowDebugConsole = onShowDebugConsole
        self.onExportDebugSnapshot = onExportDebugSnapshot
    }

    /// 열린 창은 그대로 앞으로 가져와 편집 초안과 스크롤 위치 유지.
    func present() {
        let window = window ?? makeWindow()
        if hostingView == nil {
            let diagnostics = DiagnosticsSession()
            diagnosticsSession = diagnostics
            let host = NSHostingView(
                rootView: SettingsWindowView(
                    store: store,
                    coordinator: coordinator,
                    telemetry: telemetry,
                    tabState: tabState,
                    diagnostics: diagnostics,
                    collectDiagnostics: collectDiagnostics,
                    onShowDebugConsole: onShowDebugConsole,
                    onExportDebugSnapshot: onExportDebugSnapshot
                )
            )
            window.contentView = host
            hostingView = host
        }
        repairPlacement(isFirstPresentation: !hasPresented)
        hasPresented = true
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() { window?.close() }

    func windowWillClose(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        coordinator.endLayoutEditing()
        diagnosticsSession?.close()
        diagnosticsSession = nil
        tabState.discardDrafts()
        window.contentView = NSView()
        hostingView = nil
    }

    /// 키 창을 잃으면 단축키 기록과 레이아웃 편집 종료.
    func windowDidResignKey(_ notification: Notification) {
        guard let window, notification.object as? NSWindow === window else { return }
        coordinator.endLayoutEditing()
        if window.firstResponder is HotKeyRecorderNSView { window.makeFirstResponder(nil) }
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 906, height: 650),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.title = String(localized: "Settings")
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.minSize = NSSize(width: 780, height: 520)
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.delegate = self
        window.setFrameAutosaveName("TaskbarSettings")
        hasPresented = window.setFrameUsingName("TaskbarSettings")
        self.window = window
        return window
    }

    /// 첫 표시 또는 디스플레이 변경 뒤에도 제목 막대를 사용할 수 있도록 위치 보정.
    private func repairPlacement(isFirstPresentation: Bool) {
        guard let window else { return }
        let screens = NSScreen.screens
        let visibleFrames = screens.map(\.visibleFrame)
        let preferred = preferredScreen()?.visibleFrame
        let titlebarHeight = max(1, window.frame.height - window.contentLayoutRect.height)
        guard
            let repaired = AccessoryWindowPresentation.repairedFrame(
                windowFrame: window.frame,
                titlebarHeight: titlebarHeight,
                visibleFrames: visibleFrames,
                preferredVisibleFrame: preferred,
                isFirstPresentation: isFirstPresentation
            )
        else { return }
        window.setFrame(repaired, display: false)
    }

    /// 포인터가 있는 화면을 우선 사용하고 없으면 창의 화면이나 활성 화면을 사용.
    private func preferredScreen() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) } ?? window?.screen ?? NSScreen.main
    }
}
