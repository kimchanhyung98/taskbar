import AppKit
import Combine

@MainActor
final class StatusMenuController: NSObject, NSMenuDelegate {
    private let store: AppSettingsStore
    private let settingsCoordinator: SettingsCoordinator
    private let onShowSettings: () -> Void
    private let onMenuVisibilityChanged: (Bool) -> Void
    private let onQuit: () -> Void
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let menu = NSMenu()
    let taskbarMenu = NSMenu()
    private var subscriptions: Set<AnyCancellable> = []

    init(
        store: AppSettingsStore,
        settingsCoordinator: SettingsCoordinator,
        onShowSettings: @escaping () -> Void,
        onMenuVisibilityChanged: @escaping (Bool) -> Void = { _ in },
        onQuit: @escaping () -> Void
    ) {
        self.store = store
        self.settingsCoordinator = settingsCoordinator
        self.onShowSettings = onShowSettings
        self.onMenuVisibilityChanged = onMenuVisibilityChanged
        self.onQuit = onQuit
        super.init()
        menu.delegate = self
        taskbarMenu.delegate = self
        menu.autoenablesItems = false
        taskbarMenu.autoenablesItems = false
        menu.addItem(item(String(localized: "Settings"), #selector(showSettings)))
        menu.addItem(item(String(localized: "Quit"), #selector(quit)))
        taskbarMenu.addItem(item(String(localized: "Menu Settings"), #selector(showSettings)))
        taskbarMenu.addItem(item(String(localized: "System Settings"), #selector(showSystemSettings)))
        taskbarMenu.addItem(item(String(localized: "Quit"), #selector(quit)))
        statusItem.menu = menu
        store.objectWillChange.merge(with: settingsCoordinator.objectWillChange)
            .receive(on: RunLoop.main).sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
        refresh()
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    /// 앱 활성화와 별개로 아이콘 표시 선택 유지. 숨긴 상태의 설정은 앱 다시 열기로 접근.
    private func refresh() {
        statusItem.isVisible = store.showMenuBarIcon
        statusItem.button?.image = Self.statusItemImage(badged: settingsCoordinator.pendingUpdateVersion != nil)
    }

    func popUpFromTaskbar(with event: NSEvent, in view: NSView) {
        NSMenu.popUpContextMenu(taskbarMenu, with: event, for: view)
    }

    func menuWillOpen(_ menu: NSMenu) {
        refresh()
        onMenuVisibilityChanged(true)
    }
    func menuDidClose(_ menu: NSMenu) { onMenuVisibilityChanged(false) }

    @objc private func showSettings() {
        menu.cancelTrackingWithoutAnimation()
        taskbarMenu.cancelTrackingWithoutAnimation()
        DispatchQueue.main.async { [onShowSettings] in onShowSettings() }
    }
    @objc private func showSystemSettings() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.systempreferences") else {
            return
        }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }
    @objc private func quit() { onQuit() }

    /// 업데이트가 있으면 메뉴 막대 템플릿 아이콘에 상태 점과 접근성 설명을 함께 적용.
    private static func statusItemImage(badged: Bool) -> NSImage? {
        let base =
            NSImage(named: "MenuBarIcon")
            ?? NSImage(systemSymbolName: "macwindow", accessibilityDescription: String(localized: "Taskbar"))
        guard let base else { return nil }
        base.isTemplate = true
        guard badged else {
            base.accessibilityDescription = String(localized: "Taskbar")
            return base
        }

        let size = base.size
        let image = NSImage(size: size, flipped: false) { rect in
            base.draw(in: rect)

            let diameter = max(3.5, size.width * 0.24)
            let dot = NSRect(
                x: rect.maxX - diameter,
                y: rect.maxY - diameter,
                width: diameter,
                height: diameter
            )
            let moat = dot.insetBy(dx: -1.2, dy: -1.2)
            NSGraphicsContext.current?.compositingOperation = .clear
            NSBezierPath(ovalIn: moat).fill()
            NSGraphicsContext.current?.compositingOperation = .sourceOver
            NSColor.black.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = String(localized: "Taskbar — update available")
        return image
    }

}
