import AppKit
import SwiftUI

// MARK: - Native right-click menu infrastructure
//
// The chips use a hand-built AppKit `NSMenu` instead of SwiftUI's `.contextMenu`,
// so the「退出 App」/「强制退出」pair can use AppKit's native *alternate item*
// (`isAlternate` + Option modifier): with the menu already open, holding Option
// swaps the visible item live — exactly like the system Dock. SwiftUI's
// `.contextMenu` is a static snapshot once open and cannot do this.

/// An `NSMenuItem` that runs a closure when picked (AppKit needs target/action).
final class ClosureMenuItem: NSMenuItem {
    private let handler: () -> Void
    init(_ title: String, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        target = self
    }
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func invoke() { handler() }
}

/// A transparent overlay NSView that provides a native menu on right-click /
/// control-click, while passing every other click through to the SwiftUI chip
/// beneath it (so tap-to-activate and drag-reorder are unaffected).
final class MenuHostNSView: NSView {
    var builder: (() -> NSMenu)?
    /// 由外部自己负责弹出的通道（任务条 / 胶囊右键走这条）。设了它就不再走 `builder`：
    /// Taskbar菜单是 `StatusMenuController` 持有的**同一个** `NSMenu` 实例（里面的滑块是有状态的
    /// 自绘 NSView，不能克隆），弹出时机也归它管，所以不把菜单对象漏出来。
    var popUpHandler: ((NSEvent, NSView) -> Void)?
    /// 命中过滤（屏幕坐标）。任务条底板用它把响应范围收窄到"两端空白 + 分割线"，
    /// 别的调用点不设，行为与从前完全一致。
    var shouldClaim: ((CGPoint) -> Bool)?

    func containsWindowPoint(_ point: CGPoint, in window: NSWindow) -> Bool {
        self.window === window && isMousePoint(convert(point, from: nil), in: bounds)
    }

    // Only claim right-click / control-click; return nil otherwise so the click
    // falls through to the SwiftUI content below this overlay.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil, let e = NSApp.currentEvent else { return nil }
        if let shouldClaim {
            guard let window, let superview,
                shouldClaim(window.convertPoint(toScreen: superview.convert(point, to: nil)))
            else { return nil }
        }
        switch e.type {
        case .rightMouseDown, .rightMouseUp, .rightMouseDragged:
            return self
        case .leftMouseDown, .leftMouseUp, .leftMouseDragged:
            return e.modifierFlags.contains(.control) ? self : nil
        default:
            return nil
        }
    }

    override func rightMouseDown(with event: NSEvent) { popUp(event) }
    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) { popUp(event) } else { super.mouseDown(with: event) }
    }

    private func popUp(_ event: NSEvent) {
        if let popUpHandler {
            popUpHandler(event, self)
            return
        }
        guard let menu = builder?(), !menu.items.isEmpty else { return }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }
}

struct NativeMenuHost: NSViewRepresentable {
    var onCreate: ((MenuHostNSView) -> Void)?
    var builder: (() -> NSMenu)?
    var popUpHandler: ((NSEvent, NSView) -> Void)?
    var shouldClaim: ((CGPoint) -> Bool)?

    init(builder: @escaping () -> NSMenu) {
        self.builder = builder
    }

    init(
        popUpHandler: @escaping (NSEvent, NSView) -> Void,
        shouldClaim: ((CGPoint) -> Bool)? = nil,
        onCreate: ((MenuHostNSView) -> Void)? = nil
    ) {
        self.popUpHandler = popUpHandler
        self.shouldClaim = shouldClaim
        self.onCreate = onCreate
    }

    func makeNSView(context: Context) -> MenuHostNSView {
        let v = MenuHostNSView()
        v.builder = builder
        v.popUpHandler = popUpHandler
        v.shouldClaim = shouldClaim
        onCreate?(v)
        return v
    }
    func updateNSView(_ v: MenuHostNSView, context: Context) {
        // keep the closures capturing current SwiftUI state
        v.builder = builder
        v.popUpHandler = popUpHandler
        v.shouldClaim = shouldClaim
    }
}

extension View {
    /// Attach a native AppKit right-click menu, rebuilt fresh on each open.
    func nativeContextMenu(_ builder: @escaping () -> NSMenu) -> some View {
        overlay(NativeMenuHost(builder: builder))
    }
}

// MARK: - Shared menu fragments

enum AppMenuBuilder {

    /// Render one membership descriptor as a native AppKit menu item. AppKit owns
    /// the checkmark; SwiftUI/store state is captured when the menu is rebuilt.
    static func membershipItem(_ descriptor: LauncherMembershipItem) -> NSMenuItem {
        let item = ClosureMenuItem(descriptor.label, handler: descriptor.action)
        if let isChecked = descriptor.isChecked {
            item.state = isChecked ? .on : .off
        }
        return item
    }

    /// 종료 메뉴에 Option 키로 전환하는 강제 종료 항목을 추가.
    /// 두 항목의 빈 단축키를 맞추고 두 번째 항목에 Option 대체 조건 지정.
    static func appendQuitItems(
        to menu: NSMenu,
        bundleID: String?,
        pid: pid_t? = nil,
        onForceQuit: (() -> Void)? = nil,
        runningApplication: (pid_t) -> NSRunningApplication? = { NSRunningApplication(processIdentifier: $0) },
        processStartTime: @escaping (pid_t) -> timeval? = ProcessLiveness.startTime(pid:),
        onQuit: @escaping () -> Void
    ) {
        let quit = ClosureMenuItem(String(localized: "Quit App"), handler: onQuit)
        quit.keyEquivalentModifierMask = []
        menu.addItem(quit)

        guard let bid = bundleID, bid != Bundle.main.bundleIdentifier else { return }
        let forceQuit: () -> Void
        if let onForceQuit {
            forceQuit = onForceQuit
        } else {
            guard let pid, let started = processStartTime(pid),
                let app = runningApplication(pid), app.bundleIdentifier == bid
            else { return }
            forceQuit = {
                // 메뉴가 열린 사이 PID가 재사용되면 다른 프로세스 종료 방지.
                guard !app.isTerminated, let current = processStartTime(pid),
                    current.tv_sec == started.tv_sec, current.tv_usec == started.tv_usec
                else { return }
                _ = app.forceTerminate()
            }
        }
        let force = ClosureMenuItem(String(localized: "Force Quit"), handler: forceQuit)
        force.keyEquivalentModifierMask = [.option]
        force.isAlternate = true
        menu.addItem(force)
    }

    /// Dock 式窗口列表（仅应用级图标；具体窗口卡不列）：✓ = 前台窗，◇ = 已最小化，
    /// 点击 = activate（最小化则还原）。条目来自纯 `WindowListMenuPlan`（只读快照，
    /// 菜单路径上不做任何 AX）。空列表什么都不加。
    static func appendWindowList(
        to menu: NSMenu,
        entries: [WindowMenuEntry],
        activate: @escaping (String) -> Void
    ) {
        guard !entries.isEmpty else { return }
        for entry in entries {
            let item = ClosureMenuItem(entry.title) { activate(entry.actionWindowID) }
            switch entry.marker {
            case .none:
                break
            case .front:
                item.state = .on
            case .minimized:
                // ◇：原生 Dock 的最小化标记。SF Symbol「diamond」macOS 12 就有；
                // 万一取不到（理论防御）退回文字前缀，别让标记静默消失。
                if let diamond = NSImage(
                    systemSymbolName: "diamond",
                    accessibilityDescription: String(localized: "Minimized")
                ) {
                    item.state = .on
                    item.onStateImage = diamond
                } else {
                    item.title = "◇ " + entry.title
                }
            }
            menu.addItem(item)
        }
        menu.addItem(.separator())
    }

    /// Finder-only shortcuts at the top of the Finder chip menu, plus a separator.
    static func appendFinderItems(to menu: NSMenu) {
        menu.addItem(ClosureMenuItem(String(localized: "Go to Folder…")) { triggerFinderShortcut(goToFolder: true) })
        menu.addItem(
            ClosureMenuItem(String(localized: "Connect to Server…")) { triggerFinderShortcut(goToFolder: false) }
        )
        menu.addItem(.separator())
    }

    /// 지원 브라우저에만 새 탭·비공개 창 동작 추가.
    @MainActor
    static func appendBrowserItems(to menu: NSMenu, bundleID: String?, pid: pid_t? = nil) {
        guard let bundleID, let browser = SupportedBrowser(rawValue: bundleID) else { return }
        menu.addItem(
            ClosureMenuItem(String(localized: "New Tab")) {
                BrowserMenuCommand.newTab.perform(in: browser, pid: pid)
            }
        )
        menu.addItem(
            ClosureMenuItem(String(localized: "New Private Window")) {
                BrowserMenuCommand.newPrivateWindow.perform(in: browser, pid: pid)
            }
        )
    }

    // Key codes from HIToolbox/Events.h — defined locally to avoid a Carbon dependency
    private static let keyG: CGKeyCode = 0x05  // kVK_ANSI_G
    private static let keyK: CGKeyCode = 0x28  // kVK_ANSI_K

    private static func triggerFinderShortcut(goToFolder: Bool) {
        guard
            let finder =
                NSRunningApplication
                .runningApplications(withBundleIdentifier: "com.apple.finder").first
        else { return }
        finder.activate(options: .activateIgnoringOtherApps)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) {
            let src = CGEventSource(stateID: .combinedSessionState)
            let keyCode = goToFolder ? keyG : keyK
            let flags: CGEventFlags = goToFolder ? [.maskCommand, .maskShift] : [.maskCommand]
            for keyDown in [true, false] {
                let e = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: keyDown)
                e?.flags = flags
                e?.postToPid(finder.processIdentifier)
            }
        }
    }
}
