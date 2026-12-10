import AppKit
import SwiftUI

// MARK: - AppKit 우클릭 메뉴
// 열린 메뉴에서 Option 키로 종료·강제 종료를 전환하도록 NSMenu의 대체 항목 사용.
// SwiftUI contextMenu는 열린 뒤 항목이 고정되므로 이 전환을 지원하지 않음.

/// AppKit의 target/action을 선택 시 실행할 클로저에 연결.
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

/// 보조 클릭·Control 클릭만 메뉴로 처리하고 나머지 입력은 아래 SwiftUI 칩으로 전달.
final class MenuHostNSView: NSView {
    var builder: (() -> NSMenu)?
    /// 기존 NSMenu 인스턴스를 소유 컨트롤러에서 열기 위한 처리기.
    var popUpHandler: ((NSEvent, NSView) -> Void)?
    /// 화면 좌표로 메뉴 대상 영역을 판별.
    var shouldClaim: ((CGPoint) -> Bool)?

    func containsWindowPoint(_ point: CGPoint, in window: NSWindow) -> Bool {
        self.window === window && isMousePoint(convert(point, from: nil), in: bounds)
    }

    /// 메뉴 입력만 점유하여 기본 클릭과 드래그 재정렬 보존.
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

    /// 기존 메뉴 처리기를 우선 사용하고, 없으면 최신 상태로 메뉴 구성.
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
        // 갱신된 SwiftUI 상태를 캡처하도록 클로저 교체.
        v.builder = builder
        v.popUpHandler = popUpHandler
        v.shouldClaim = shouldClaim
    }
}

extension View {
    /// 열 때마다 새로 구성하는 AppKit 보조 클릭 메뉴 연결.
    func nativeContextMenu(_ builder: @escaping () -> NSMenu) -> some View {
        overlay(NativeMenuHost(builder: builder))
    }
}

// MARK: - 공통 메뉴 항목

enum AppMenuBuilder {

    /// 메뉴를 구성할 때 고정 상태를 읽고 AppKit 체크 표시로 변환.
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
        guard !FinderTaskbarPolicy.isFinder(bundleID) else { return }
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

    /// 스냅샷에서 앱의 창 목록을 구성해 메뉴를 여는 동안 AX 조회를 피함.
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
                // 상태 이미지가 없을 때에도 최소화 표시는 유지.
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

    /// Finder 메뉴에 폴더 이동·서버 연결 단축 동작과 구분선 추가.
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

    // Carbon 의존성 없이 사용할 HIToolbox/Events.h의 키 코드.
    private static let keyG: CGKeyCode = 0x05  // kVK_ANSI_G
    private static let keyK: CGKeyCode = 0x28  // kVK_ANSI_K

    /// Finder 활성화 후 해당 프로세스에 단축키 전달.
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
