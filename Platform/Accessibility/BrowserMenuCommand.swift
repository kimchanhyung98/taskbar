import AppKit
import ApplicationServices

enum SupportedBrowser: String, CaseIterable {
    case safari = "com.apple.Safari"
    case chrome = "com.google.Chrome"
    case firefox = "org.mozilla.firefox"
}

enum BrowserMenuCommand {
    case newTab
    case newPrivateWindow

    struct Shortcut: Equatable {
        let key: String
        let modifiers: AXMenuItemModifiers

        init(_ key: String, _ modifiers: AXMenuItemModifiers = []) {
            self.key = key.lowercased()
            self.modifiers = modifiers
        }

        /// 사용자가 다른 메뉴에 같은 키를 배정했는지 키 문자와 Command·Shift 조합으로 확인.
        func matchesUserEquivalent(_ equivalent: String) -> Bool {
            guard let letter = equivalent.last, String(letter).lowercased() == key else { return false }
            let prefix = Set(equivalent.dropLast())
            guard prefix.contains("@"), prefix.isSubset(of: ["@", "$"]) else { return false }
            return modifiers.contains(.shift) == (prefix.contains("$") || letter.isUppercase)
        }
    }

    struct MenuEntry {
        let shortcut: Shortcut?
        let enabled: Bool
    }

    /// 브라우저별 파일 메뉴 단축키 선택. Firefox의 비공개 창은 Shift-Command-P 사용.
    func shortcut(in browser: SupportedBrowser) -> Shortcut {
        switch self {
        case .newTab: return Shortcut("t")
        case .newPrivateWindow: return Shortcut(browser == .firefox ? "p" : "n", .shift)
        }
    }

    enum Selection: Equatable {
        case otherMenu, unavailable
        case item(Int)
    }

    /// 번역된 이름에 의존하지 않고 새 창·새 탭 단축키로 파일 메뉴 식별.
    func select(in entries: [MenuEntry], browser: SupportedBrowser) -> Selection {
        guard entries.contains(where: { $0.shortcut == Shortcut("n") }),
            entries.contains(where: { $0.shortcut == Shortcut("t") })
        else { return .otherMenu }
        let target = shortcut(in: browser)
        let matches = entries.indices.filter { entries[$0].shortcut == target }
        guard matches.count == 1, let index = matches.first, entries[index].enabled else { return .unavailable }
        return .item(index)
    }

    /// 카드의 PID 또는 고정 아이콘의 번들 ID로 실행 대상 선택. 고정 앱이 종료되어 있으면 먼저 실행.
    @MainActor
    func perform(in browser: SupportedBrowser, pid: pid_t?) {
        guard AXIsProcessTrusted() else { return }
        // 같은 키를 쓰는 사용자 설정이 있으면 기본 단축키만으로 명령을 구별할 수 없어 중단.
        let target = shortcut(in: browser)
        let key = "NSUserKeyEquivalents" as CFString
        let global = CFPreferencesCopyValue(
            key,
            kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        for preferences in [CFPreferencesCopyAppValue(key, browser.rawValue as CFString), global] {
            let overrides = preferences as? [String: String]
            if overrides?.values.contains(where: target.matchesUserEquivalent) == true { return }
        }
        if let pid {
            // 카드의 프로세스가 종료됐으면 같은 번들의 다른 인스턴스에 명령을 전달하지 않음.
            if let app = NSRunningApplication(processIdentifier: pid) {
                perform(in: app, browser: browser)
            }
            return
        }

        let running = NSRunningApplication.runningApplications(withBundleIdentifier: browser.rawValue)
            .filter { !$0.isTerminated }
        if let app = running.first(where: \.isActive) ?? running.first {
            perform(in: app, browser: browser)
            return
        }
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.rawValue),
            Bundle(url: url)?.bundleIdentifier == browser.rawValue
        else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: AppLaunchOpenConfiguration.make()) { app, _ in
            guard let app else { return }
            Task { @MainActor in self.perform(in: app, browser: browser) }
        }
    }

    /// 대상 앱을 표시한 뒤 백그라운드에서 준비된 AX 메뉴 탐색. 실행 직전에 요소 소유 PID 재확인.
    @MainActor
    private func perform(in app: NSRunningApplication, browser: SupportedBrowser) {
        guard app.bundleIdentifier == browser.rawValue, !app.isTerminated else { return }
        if app.isHidden { app.unhide() }
        if #available(macOS 14, *) {
            app.activate()
        } else {
            app.activate(options: .activateIgnoringOtherApps)
        }

        DispatchQueue.global(qos: .userInitiated).async {
            let pid = app.processIdentifier
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.25)
            let deadline = ProcessInfo.processInfo.systemUptime + 4
            while !app.isTerminated, ProcessInfo.processInfo.systemUptime < deadline {
                if let bar = AXWindowReader().elementAttribute(
                    kAXMenuBarAttribute as CFString,
                    from: application,
                    maxAttempts: 1
                ), let menus = Self.children(of: bar), !menus.isEmpty {
                    switch self.findItem(in: menus, browser: browser, deadline: deadline) {
                    case .ready(let item):
                        var owner: pid_t = 0
                        guard AXUIElementGetPid(item, &owner) == .success, owner == pid, !app.isTerminated else {
                            return
                        }
                        // 응답이 늦어도 브라우저에서 명령을 처리했을 수 있어 AXPress는 한 번만 전송.
                        AXUIElementPerformAction(item, kAXPressAction as CFString)
                        return
                    case .unavailable: return
                    case .loading: break
                    }
                }
                Thread.sleep(forTimeInterval: 0.12)
            }
        }
    }

    private enum MenuLookup {
        case loading
        case unavailable
        case ready(AXUIElement)
    }

    /// 준비 중인 메뉴는 기한 내 다시 조회. 비활성·중복 명령은 실행 중단.
    private func findItem(in menus: [AXUIElement], browser: SupportedBrowser, deadline: TimeInterval) -> MenuLookup {
        for menu in menus {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return .unavailable }
            guard let submenu = Self.children(of: menu)?.first, let items = Self.children(of: submenu) else { continue }
            var entries: [MenuEntry] = []
            for item in items {
                guard ProcessInfo.processInfo.systemUptime < deadline else { return .unavailable }
                entries.append(Self.entry(for: item))
            }
            switch select(in: entries, browser: browser) {
            case .item(let index): return .ready(items[index])
            case .unavailable: return .unavailable
            case .otherMenu: continue
            }
        }
        return .loading
    }

    /// 큰 메뉴가 한 번의 AX 요청을 점유하지 않도록 자식 요소를 최대 64개로 제한.
    private static func children(of element: AXUIElement) -> [AXUIElement]? {
        AXUIElementSetMessagingTimeout(element, 0.25)
        var values: CFArray?
        guard AXUIElementCopyAttributeValues(element, kAXChildrenAttribute as CFString, 0, 64, &values) == .success
        else { return nil }
        return values as? [AXUIElement]
    }

    /// 키·보조 키·활성 상태를 한 번에 읽어 하나라도 누락된 항목은 선택에서 제외.
    private static func entry(for item: AXUIElement) -> MenuEntry {
        AXUIElementSetMessagingTimeout(item, 0.25)
        let keys = [kAXMenuItemCmdCharAttribute, kAXMenuItemCmdModifiersAttribute, kAXEnabledAttribute] as CFArray
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(item, keys, [], &values) == .success,
            let fields = values as? [Any], fields.count == 3,
            let key = fields[0] as? String, let flags = fields[1] as? NSNumber, let enabled = fields[2] as? Bool
        else { return MenuEntry(shortcut: nil, enabled: false) }
        return MenuEntry(shortcut: Shortcut(key, AXMenuItemModifiers(rawValue: flags.uint32Value)), enabled: enabled)
    }
}
