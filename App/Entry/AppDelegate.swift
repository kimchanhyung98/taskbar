import AppKit
import Combine
import QuartzCore
import SwiftUI
import os

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// 안내 창 제목은 InfoPlist.xcstrings의 앱 표시 이름을 사용.
    static var localizedDisplayName: String {
        (Bundle.main.localizedInfoDictionary?["CFBundleDisplayName"] as? String)
            ?? (Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String)
            ?? "Taskbar"
    }

    /// Must be the **first** stored property: every other store writes defaults inside its own
    /// init, so a snapshot taken one step later can no longer tell a prior install apart.
    private let installLineage = InstallLineage.capture()
    private let inventoryLog = WindowInventoryAnomalyLog()
    /// 在场屏幕表的唯一来源：窗口清单（归属键）与任务条投影（多屏 ④ 按屏过滤）都读它。
    let displayTopologyStore = DisplayTopologyStore(initialSnapshot: DisplayIdentity.topologySnapshot())
    private(set) lazy var runtime = AppRuntime(
        inventoryLog: inventoryLog,
        displayTableProvider: { [displayTopologyStore] in displayTopologyStore.table },
        isAccessibilityTrusted: { [weak self] in self?.cachedAccessibilityTrusted ?? false }
    )
    // Dock 목록을 시작 메뉴로 가져오기 전에 기존 작업표시줄 고정 이관을 완료.
    let keptAppStore = KeptAppStore()
    let drawerStore = DrawerStore()
    let badgeStore = BadgeStore()
    lazy var stripOrderStore = StripOrderStore(
        keptIDsProvider: { [keptAppStore] in Set(keptAppStore.bundleIDs) },
        stableKeptOrderProvider: { [keptAppStore] in keptAppStore.bundleIDs },
        inventoryLog: inventoryLog
    )
    let startMenuCatalog = StartMenuCatalog()
    let settingsStore = AppSettingsStore()
    /// 공유 동의는 일반 설정과 분리하며 허용된 설정 요약만 기록기에 전달.
    private lazy var telemetry = TelemetryRecorder(
        transport: PostHogTelemetryTransport(),
        snapshot: { [settingsStore] in
            TelemetrySettingsSnapshot(
                autoHide: settingsStore.edgeAutoHideEnabled,
                windowLift: settingsStore.windowLiftEnabled,
                generalWindowLift: settingsStore.generalWindowLiftEnabled,
                groupTasksByApp: settingsStore.groupTasksByApp,
                desktopScope: settingsStore.taskbarDesktopScope.rawValue,
                screenMode: settingsStore.taskbarScreenPlacement.mode.rawValue,
                startMenuStyle: settingsStore.theme.rawValue
            )
        },
        setLocalLogging: { enabled in
            IssueLog.shared.setEnabled(enabled && DebugSwitch.issueLog.isEnabled())
        }
    )
    lazy var recentAppStore = RecentAppStore(limit: settingsStore.recentAppLimit)
    lazy var runningApplicationStore = RunningApplicationStore(onActivation: { [badgeStore] bundleID in
        badgeStore.acknowledgeActivation(of: bundleID)
    })
    private var panelCoordinator: TaskbarScreenOrchestrator?
    private var windowLiftAvoidanceController: WindowLiftAvoidanceController?
    private lazy var launchAtLoginService = LaunchAtLoginService()
    private lazy var nativeDockPreferencesService = NativeDockPreferencesService()
    private let updateService = SparkleUpdateService()
    private lazy var settingsCoordinator = SettingsCoordinator(
        store: settingsStore,
        drawerStore: drawerStore,
        keptAppStore: keptAppStore,
        recentAppStore: recentAppStore,
        launchAtLoginService: launchAtLoginService,
        nativeDockPreferencesService: nativeDockPreferencesService,
        updateService: updateService,
        // 改键的真实注册入口。临时副本没有 monitor（也进不了设置窗口），兜底报失败。
        hotKeyRegistrar: { [weak self] shortcut in
            guard let self, !self.hotKeysReleased, !self.isRecordingHotKey else { return .monitorUnavailable }
            return self.edgeToggleHotKey?.update(shortcut: shortcut) ?? .monitorUnavailable
        },
        startMenuHotKeyRegistrar: { [weak self] in self?.updateStartMenuHotKey($0) ?? .monitorUnavailable },
        hotKeyRecordingChanged: { [weak self] in self?.setHotKeyRecording($0) }
    )
    private lazy var settingsWindowController = SettingsWindowController(
        store: settingsStore,
        coordinator: settingsCoordinator,
        telemetry: telemetry,
        collectDiagnostics: { [weak self] includesTitles, completion in
            guard let self else { return }
            DiagnosticSnapshotCollector.collect(
                runtime: self.runtime,
                orchestrator: self.panelCoordinator,
                store: self.settingsStore,
                kept: self.keptAppStore,
                drawer: self.drawerStore,
                appVersion: self.settingsCoordinator.versionTitle,
                includeTitles: includesTitles,
                completion: completion
            )
        },
        // 直通 showWelcomeWindow()，不走 presentWelcomeGuideIfNeeded()——那条对
        // hasSeenWelcome 已置位的存量用户永远静默跳过，而存量用户正是这个入口的全部受众。
        // 入口 2026-09-01 从状态栏菜单搬进设置卡「通用」页（owner 拍板）；直通这一点不变。
        onShowWelcomeGuide: { [weak self] in self?.showWelcomeWindow() }
    )
    /// 常驻切换全局快捷键。回调只切设置（经 settingsStore），不经过 panelCoordinator——
    /// 后者在权限引导完成前是 nil，settingsStore 从 AppDelegate 构造起即存在。
    private var edgeToggleHotKey: GlobalHotKeyMonitor?
    private var startMenuHotKey: GlobalHotKeyMonitor?
    private var hotKeysReleased = false
    private var isRecordingHotKey = false
    private var terminationTask: Task<Void, Never>?
    private var debugWindow: NSWindow?
    /// 只在 `DOCK_HOVER_TRACE=1` 时存在，见 `startMainLoopStallProbeIfTracing`。
    private var mainLoopStallProbe: Timer?
    private var permissionWindow: NSWindow?
    private var permissionHostingView: NSHostingView<PermissionOnboardingWindowContent>?
    private var welcomeWindow: NSWindow?
    private var welcomeDockGuide: WelcomeGuideDecision.Outcome = .present
    private var workspaceObservers: [NSObjectProtocol] = []
    private var badgeSubscriptions: Set<AnyCancellable> = []
    private var startMenuHistorySubscription: AnyCancellable?
    private var windowLiftSettingSubscription: AnyCancellable?
    /// Lives for the whole process: the guide windows need the appearance too, so it is never
    /// cancelled with the taskbar's subscriptions.
    private var appearanceSubscription: AnyCancellable?
    private let permissionService = PermissionService()
    private var installLocation: AppInstallLocation = .other
    private var permissionCoordinator: PermissionRecoveryCoordinator?
    private var launchPermissionCheck: Task<Void, Never>?
    private var permissionWatchdogTimer: Timer?
    private var permissionWatchdogGate = PermissionWatchdogGate()
    private var cachedAccessibilityTrusted = false
    private var hasStartedApp = false
    private var isNativeDockSessionReady = false
    private let permissionLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "permissions")
    private lazy var statusMenuController = StatusMenuController(
        store: settingsStore,
        settingsCoordinator: settingsCoordinator,
        isAccessibilityTrusted: { [weak self] in self?.cachedAccessibilityTrusted ?? false },
        onShowDebugConsole: { [weak self] in self?.showDebugConsole() },
        onExportDebugSnapshot: { [weak self] in self?.exportDebugSnapshot() },
        onShowSettings: { [weak self] in self?.openSettings(nil) },
        onMenuVisibilityChanged: { [weak self] isOpen in
            self?.panelCoordinator?.setTaskbarMenuOpen(isOpen)
        },
        onQuit: { NSApp.terminate(nil) },
        hotKeyGlyphs: { [weak self] in
            self?.edgeToggleHotKey?.shortcut.displayGlyphs
                ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs
        },
        isToggleHotKeyRegistered: { [weak self] in self?.edgeToggleHotKey?.isRegistered ?? false },
        connectedScreens: { DisplayIdentity.connectedScreenOptions() }
    )

    func applicationDidFinishLaunching(_ notification: Notification) {
        // 行缓冲 stdout：从命令行/后台启动时，print() 输出到文件默认是块缓冲，
        // 日志要攒满缓冲区才落盘。改成行缓冲后每条 print 立即写出，便于实时读日志。
        setvbuf(stdout, nil, _IOLBF, 0)
        telemetry.start()

        startMainLoopStallProbeIfTracing()

        let isFreshInstall = installLineage == .pristine
        // 全新安装把最大化避让播种为开；老用户维持关（它会改写别人应用的窗口尺寸，
        // 不能靠一次升级静默打开）。理由见 `AppSettingsStore.prepareThemeForFreshInstall`。
        if isFreshInstall {
            settingsStore.prepareThemeForFreshInstall(lineage: installLineage)
            settingsStore.prepareNativeDockForFreshInstall(lineage: installLineage)
            keptAppStore.seedSystemAppLauncherForFreshInstall(lineage: installLineage) {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
            }
        }

        // The appearance setting is applied here and only here (`nil` = follow macOS). The frosted
        // material and Liquid Glass follow the **window's** `effectiveAppearance`, and SwiftUI's
        // `colorScheme` — which picks the `DockThemeTokens` column — comes from the same place, so
        // text and plate flip together. Do not set `appearance` on an individual panel or hosting
        // view: every window leaves it unset and inherits this one, including those created later
        // on demand (drawer, bubble, drag carrier) and the menus. The stack popups pin `darkAqua`
        // on their glass view alone (`stack-popup.md`).
        //
        // It stays ahead of the three launch branches (relocation guide, permission guide, normal
        // start) so each one's first window opens in the right appearance. `@Published` emits the
        // current value on subscription, which is what applies it at launch.
        appearanceSubscription = settingsStore.$appearanceMode
            .sink { NSApp.appearance = $0.nsAppearance }

        // 位置分类必须排在接管其他实例和注册热键**之前**。
        // 挂载磁盘映像双击运行时，那份临时副本一旦执行 terminateOtherInstances()，
        // 就会把用户正在用的 /Applications 实例杀掉，自己却只显示一个搬家引导；
        // 抢注了全局热键还会让正常实例的 ⌥⇧⌘D 失灵。
        let location = AppInstallLocation(
            bundleURL: Bundle.main.bundleURL,
            isReadOnlyVolume: { [permissionService] in permissionService.isReadOnlyVolume($0) }
        )
        installLocation = location
        launchPermissionCheck = Task { [weak self, permissionService] in
            let trusted = location.isTransient ? false : await permissionService.queryTrust()
            guard !Task.isCancelled, let self else { return }
            self.launchPermissionCheck = nil
            self.finishLaunch(location: location, trusted: trusted)
        }
    }

    private func finishLaunch(location: AppInstallLocation, trusted: Bool) {
        cachedAccessibilityTrusted = trusted
        logPermissionLaunch(installLocation: location, isTrusted: trusted)

        if !location.isTransient {
            let previousInstances = terminateOtherInstances()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let error = await self.settingsCoordinator.startNativeDockSession(
                    reapplyRequestedDelay: trusted && self.settingsStore.isEnabled
                ) {
                    let deadline = ProcessInfo.processInfo.systemUptime + 5
                    // 이전 인스턴스가 Dock 복원을 마친 뒤 현재 세션의 기준값을 읽도록 대기.
                    while previousInstances.contains(where: { !$0.isTerminated }) {
                        guard ProcessInfo.processInfo.systemUptime < deadline else { throw CancellationError() }
                        try await Task.sleep(nanoseconds: 100_000_000)
                    }
                }
                if let error {
                    Logger(subsystem: TaskbarIdentity.bundleID, category: "native-dock")
                        .error("Dock 시작 설정 복구 실패: \(error.localizedDescription, privacy: .public)")
                }
                self.isNativeDockSessionReady = true
                self.presentWelcomeGuideIfNeeded()
            }

            // 先注册热键再建状态菜单：菜单构建时要读注册状态决定是否显示快捷键提示。
            // Carbon 热键不依赖辅助功能权限，不用等权限引导分支。
            // 用户自定义过就用存的组合；坏数据在 store 读入时已回落 nil（= 默认 ⌥⇧⌘D）。
            let shortcut =
                settingsStore.edgeToggleShortcut.map(GlobalHotKeyShortcut.init(stored:))
                ?? .edgeAutoHideMode
            let hotKey = GlobalHotKeyMonitor(shortcut: shortcut) { [weak self] in
                self?.settingsStore.toggleEdgeAutoHideMode()
            }
            edgeToggleHotKey = hotKey
            let hotKeyStatus = settingsStore.isEnabled ? hotKey.start() : .registered
            if hotKeyStatus != .registered {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "hotkey")
                    .warning("常驻切换全局快捷键注册失败：\(String(describing: hotKeyStatus), privacy: .public)，本次启动不重试")
            }

            if let stored = settingsStore.startMenuShortcut,
                case .failure(let error) = settingsCoordinator.applyStartMenuShortcut(stored)
            {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "hotkey")
                    .warning("시작 메뉴 단축키 등록 실패: \(String(describing: error), privacy: .public)")
            }

            #if DEBUG
            // 자동 구성 파일이 없을 때만 개발 기본값 복원. 최초 테마 선택은 사용자에게 맡김.
            if CommandLine.arguments.contains("--reset-taskbar-settings"), !settingsStore.isFirstRunThemePending,
                !StartupConfiguration.preservesSettingsOnDebugReset,
                case .failure(let error) = settingsCoordinator.resetTaskbarSettings()
            {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "settings")
                    .error("개발 실행 시 작업표시줄 설정 재설정 실패: \(String(describing: error), privacy: .public)")
            }
            #endif

            _ = statusMenuController

            // 自动更新只在正常安装的副本上跑。挂载在 DMG 里的临时副本更新自己毫无意义
            // ——它卸载就没了——和上面不给它注册全局热键、不向系统申请权限是同一条理由。
            updateService.start()
        }

        let coordinator = PermissionRecoveryCoordinator(
            handler: self,
            permissionService: permissionService,
            installLocation: location
        )
        permissionCoordinator = coordinator
        coordinator.launched(trusted: trusted)
        // 오류는 설정 창에서 한 번 안내하고 기존 작업표시줄은 계속 사용.
        if StartupConfiguration.launchError != nil { openSettings(nil) }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // 用户从系统设置切回来时立刻复检，不用等下一次轮询。
        permissionCoordinator?.applicationDidBecomeActive()
        if !installLocation.isTransient {
            Task { @MainActor [weak self] in
                _ = await self?.settingsCoordinator.refreshLaunchAtLoginState()
            }
        }
    }

    private func logPermissionLaunch(installLocation: AppInstallLocation, isTrusted: Bool) {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = info?["CFBundleVersion"] as? String ?? "unknown"
        permissionLogger.info(
            """
            permission launch version=\(version, privacy: .public) \
            build=\(build, privacy: .public) \
            location=\(installLocation.rawValue, privacy: .public) \
            trusted=\(isTrusted, privacy: .public) \
            bundlePath=\(Bundle.main.bundleURL.path, privacy: .private(mask: .hash))
            """
        )
    }

    /// 同一个 bundle id 的另一份包（`/Applications` 正式包 vs 构建目录里的开发包）可以
    /// 同时运行，屏幕上就会出现两条一模一样的任务条，测到的是哪个版本谁也说不清——
    /// 2026-07-21 因此把一个其实没验证过的修复判成「不行」并整个回退。
    ///
    /// 采取「后启动的接管」：新实例踢掉旧实例。反过来（新的自己退出）会挡住开发时的
    /// 验证构建，也和 `Scripts/build_and_run.sh` 先 pkill 再启动的既有行为矛盾。
    /// 用礼貌的 `terminate()` 而不是强杀，让旧实例的 `stopAndRestore` 把被抬起的窗口
    /// 还原回去；只有它迟迟不退时才强制结束，避免"两个任务条"这个原始症状复发。
    private func terminateOtherInstances() -> [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != myPID && !$0.isTerminated }
        guard !others.isEmpty else { return [] }

        let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "instance")
        for app in others {
            logger.warning(
                """
                Terminating existing Taskbar instance: pid=\(app.processIdentifier, privacy: .public) \
                path=\(app.bundleURL?.path ?? "(unknown)", privacy: .public)
                """
            )
            app.terminate()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            for app in others where !app.isTerminated {
                logger.error("旧实例 pid=\(app.processIdentifier, privacy: .public) 3 秒内未退出，强制结束")
                app.forceTerminate()
            }
        }
        return others
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 최초 조회 중에는 이 프로세스가 Dock 설정이나 다른 창을 변경하기 전.
        if let launchPermissionCheck {
            launchPermissionCheck.cancel()
            return .terminateNow
        }
        // 창 복원을 기다리는 동안에도 이벤트 루프는 동작하므로 단축키 입력과 권한 복구 작업을 먼저 중단.
        releaseHotKey()
        permissionCoordinator?.terminationRequested()

        guard terminationTask == nil else { return .terminateLater }
        guard !installLocation.isTransient else { return .terminateNow }

        terminationTask = Task { @MainActor [weak self] in
            guard let self else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            await self.settingsCoordinator.waitForActivationChange()
            async let dockError = self.settingsCoordinator.finishNativeDockSession()
            if let controller = self.windowLiftAvoidanceController, self.cachedAccessibilityTrusted,
                await self.permissionService.queryTrust()
            {
                await controller.stopAndRestore()
            }
            if let error = await dockError {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "native-dock")
                    .error("Dock 종료 설정 복원 실패: \(error.localizedDescription, privacy: .public)")
            }
            self.terminationTask = nil
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        IssueLog.shared.flush()
        telemetry.stop()
        releaseHotKey()
        permissionCoordinator?.terminationRequested()
        windowLiftAvoidanceController?.stop()
        // 私有空间进程一死 WindowServer 自会回收，这里只是不留垃圾空间。
        panelCoordinator?.overlaySpaceHost?.tearDown()
        startMenuHistorySubscription = nil
        recentAppStore.stop()
        startMenuCatalog.stop()
        runtime.stop()
    }

    // MARK: - 首次运行欢迎引导

    /// 런타임 시작과 Dock 세션 준비가 모두 끝나면 최초 권장 설정 안내를 판정.
    private func presentWelcomeGuideIfNeeded() {
        guard hasStartedApp, settingsStore.isEnabled, isNativeDockSessionReady, welcomeWindow == nil,
            terminationTask == nil,
            settingsStore.isFirstRunThemePending || !settingsStore.hasSeenWelcome
        else { return }

        Task { @MainActor [weak self] in
            guard let self else { return }
            let canWrite = self.nativeDockPreferencesService.isAvailable
            let state = canWrite ? await self.nativeDockPreferencesService.currentAutohideState() : nil
            guard self.welcomeWindow == nil, self.panelCoordinator != nil, self.terminationTask == nil else { return }
            let dockGuide = WelcomeGuideDecision.evaluate(
                hasSeenWelcome: self.settingsStore.hasSeenWelcome,
                canWriteDockPreferences: canWrite,
                dockAutohideEnabled: state?.enabled
            )
            if self.settingsStore.isFirstRunThemePending {
                self.showWelcomeWindow(initialTheme: self.settingsStore.theme, dockGuide: dockGuide)
            } else if dockGuide == .present {
                self.showWelcomeWindow()
            } else if dockGuide == .skipAndMarkSeen {
                self.settingsStore.setHasSeenWelcome(true)
            }
        }
    }

    private func showWelcomeWindow(
        initialTheme: TaskbarTheme? = nil,
        dockGuide: WelcomeGuideDecision.Outcome = .present
    ) {
        guard settingsStore.isEnabled, !settingsCoordinator.isChangingActivation else { return }
        if let welcomeWindow {
            welcomeWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        welcomeDockGuide = dockGuide
        let showsDockRecommendations = dockGuide == .present
        let content = WelcomeGuideWindowContent(
            initialTheme: initialTheme,
            showsDockRecommendations: showsDockRecommendations,
            onApply: { [weak self] selection in self?.applyWelcomeSelection(selection) },
            onDismiss: { [weak self] in self?.dismissWelcomeGuide() }
        )
        let hosting = NSHostingView(rootView: content)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: WelcomeGuideView.contentWidth, height: 320),
            // 안내 창을 직접 닫아도 '나중에'를 선택한 것으로 기록.
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = Self.localizedDisplayName
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        window.delegate = self
        welcomeWindow = window

        // ScrollView 안쪽 콘텐츠의 자연 높이를 별도 측정.
        let probe = NSHostingView(
            rootView: WelcomeGuideView(
                initialTheme: initialTheme,
                showsDockRecommendations: showsDockRecommendations,
                onApply: { _ in },
                onDismiss: {}
            )
        )
        probe.setFrameSize(NSSize(width: WelcomeGuideView.contentWidth, height: 0))
        probe.layoutSubtreeIfNeeded()
        let available = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        window.setContentSize(
            NSSize(
                width: WelcomeGuideView.contentWidth,
                height: max(200, min(probe.fittingSize.height, available - 80))
            )
        )

        window.center()
        window.makeKeyAndOrderFront(nil)
        // 보조 앱 정책을 유지하면서 안내 창을 전면에 표시.
        NSApp.activate(ignoringOtherApps: true)
    }

    /// 「应用推荐设置」：按用户勾了哪几条写系统 Dock 偏好。隐藏那一档是自动隐藏 + 不唤醒
    /// （owner 2026-08-20 定的推荐档位）。
    ///
    /// 走 `applyNativeDock(recommendations:)` 这个唯一写入口，四象限回读和镜像同步都是白拿的；
    /// 别在这里另起一条 defaults 写入。三条合成一次 `killall Dock`，屏幕只闪一次。
    private func applyWelcomeSelection(_ selection: WelcomeGuideSelection) {
        guard settingsStore.isEnabled, !settingsCoordinator.isChangingActivation else { return }
        if settingsStore.isFirstRunThemePending, let theme = selection.theme,
            settingsStore.edgeToggleShortcut != nil || settingsStore.startMenuShortcut != nil,
            case .failure = settingsCoordinator.applyTheme(theme)
        {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Couldn’t Reset Taskbar Settings")
            alert.informativeText = String(
                localized: "The keyboard shortcuts could not be reset. Your theme and saved settings have been kept."
            )
            alert.addButton(withTitle: String(localized: "OK"))
            alert.runModal()
            return
        }
        settingsStore.finishWelcomeGuide(
            theme: selection.theme,
            dockGuide: welcomeDockGuide,
            hidesDock: selection.hidesDock
        )
        closeWelcomeWindow()

        let recommendations = selection.recommendations(hideDelay: AppSettingsStore.neverWakeDelay)
        // 선택 항목이 없으면 Dock을 재시작할 필요가 없음.
        guard !recommendations.isEmpty else { return }

        Task { @MainActor [weak self] in
            guard let self, self.settingsStore.isEnabled, !self.settingsCoordinator.isChangingActivation else { return }
            let outcome = await self.settingsCoordinator.applyNativeDock(
                recommendations: recommendations
            )
            guard let error = outcome.error else { return }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "Couldn’t Change Dock Settings")
            alert.informativeText = error.localizedDescription
            alert.addButton(withTitle: String(localized: "OK"))
            NSApp.activate(ignoringOtherApps: true)
            alert.runModal()
        }
    }

    /// 「以后再说」，以及直接叉掉窗口。**照样记成已看过**——不再骚扰；
    /// 想改的人走状态栏菜单里那条系统 Dock 滑杆。
    private func dismissWelcomeGuide() {
        settingsStore.finishWelcomeGuide(theme: nil, dockGuide: welcomeDockGuide)
        closeWelcomeWindow()
    }

    private func closeWelcomeWindow() {
        guard let window = welcomeWindow else { return }
        welcomeWindow = nil
        window.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    /// 引导窗口。文案长度随状态变化很大（排障区展开时几乎翻倍），
    /// 所以宽度固定、高度跟着内容走，并以当前屏幕可视高度封顶。
    private func showPermissionWindow() {
        guard let coordinator = permissionCoordinator else { return }
        if let permissionWindow {
            resizePermissionWindowToFit()
            permissionWindow.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingView(rootView: PermissionOnboardingWindowContent(coordinator: coordinator))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: PermissionOnboardingView.contentWidth, height: 260),
            styleMask: [.titled, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = Self.localizedDisplayName
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        permissionWindow = window
        permissionHostingView = hosting
        resizePermissionWindowToFit()
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func resizePermissionWindowToFit() {
        guard let window = permissionWindow, let coordinator = permissionCoordinator else { return }

        // 用一次性探针量「不加滚动时的自然高度」：真正的根视图外面套了 ScrollView，
        // 它自己的 fittingSize 量不出内容有多高。
        let probe = NSHostingView(rootView: PermissionOnboardingView(coordinator: coordinator))
        probe.setFrameSize(NSSize(width: PermissionOnboardingView.contentWidth, height: 0))
        probe.layoutSubtreeIfNeeded()
        let natural = probe.fittingSize.height

        let available = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
        let height = max(200, min(natural, available - 80))
        let size = NSSize(width: PermissionOnboardingView.contentWidth, height: height)
        guard window.contentView?.frame.size != size else { return }

        let before = window.frame
        window.setContentSize(size)
        // 保持视觉中心不动，别让窗口在文案变长时往下窜。
        let after = window.frame
        window.setFrameOrigin(
            NSPoint(
                x: before.midX - after.width / 2,
                y: before.midY - after.height / 2
            )
        )
    }

    private func closePermissionWindow() {
        permissionWindow?.orderOut(nil)
        permissionWindow?.close()
        permissionWindow = nil
        permissionHostingView = nil
    }

    private func startTaskbarRuntime() {
        displayTopologyStore.apply(DisplayIdentity.topologySnapshot())
        runningApplicationStore.start()
        startMenuHistorySubscription = settingsStore.$recentAppLimit
            .combineLatest(settingsStore.$theme, settingsStore.$showFrequentApps, settingsStore.$recordsAppUsage)
            .sink { [recentAppStore] limit, theme, showFrequent, recording in
                recentAppStore.setRecordingEnabled(recording)
                recentAppStore.setLimit(limit)
                recentAppStore.setTracksFrequency(theme == .windows10 && showFrequent)
            }
        recentAppStore.start()
        startMenuCatalog.start()
        runtime.start(settingsStore: settingsStore)

        runningApplicationStore.$runningBundleIDs
            .removeDuplicates()
            .sink { [badgeStore] running in
                badgeStore.setRunningBundleIDs(running)
            }
            .store(in: &badgeSubscriptions)
        settingsStore.$badgeAttentionEnabled
            .removeDuplicates()
            .sink { [badgeStore] enabled in
                badgeStore.setAttentionEnabled(enabled)
            }
            .store(in: &badgeSubscriptions)
        let workspace = NSWorkspace.shared
        badgeStore.setReduceMotion(workspace.accessibilityDisplayShouldReduceMotion)
        workspace.notificationCenter.publisher(for: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification)
            .receive(on: DispatchQueue.main)
            .sink { [badgeStore] _ in
                badgeStore.setReduceMotion(workspace.accessibilityDisplayShouldReduceMotion)
            }
            .store(in: &badgeSubscriptions)

        let coordinator = TaskbarScreenOrchestrator(
            runtime: runtime,
            drawerStore: drawerStore,
            badgeStore: badgeStore,
            stripOrderStore: stripOrderStore,
            startMenuCatalog: startMenuCatalog,
            recentAppStore: recentAppStore,
            settingsStore: settingsStore,
            keptAppStore: keptAppStore,
            runningApplicationStore: runningApplicationStore,
            displayTopologyStore: displayTopologyStore
        )
        panelCoordinator = coordinator
        runtime.onToggleStartMenu = { [weak coordinator] in coordinator?.toggleStartMenu() }
        // Menu height slider ↔ every bar's grip-drag transaction. Weak: the orchestrator is
        // dropped on permission loss.
        settingsCoordinator.layoutSessionBeginHandler = { [weak coordinator] kind in
            coordinator?.beginLayoutSession(kind) ?? 0
        }
        settingsCoordinator.layoutSessionEndHandler = { [weak coordinator] token in
            coordinator?.endLayoutSession(token: token)
        }
        settingsCoordinator.layoutSessionAcceptsHandler = { [weak coordinator] token, kind in
            coordinator?.layoutSession.accepts(token, kind: kind) == true
        }
        // 右键任务条 / 胶囊弹Taskbar菜单。走到这里说明已授权且不是临时副本，
        // 状态栏菜单必然已经建好（`applicationDidFinishLaunching` 的非临时分支），
        // 不存在"凭空造出一个状态栏图标"的问题。
        coordinator.onRequestTaskbarMenu = { [weak self] event, view in
            self?.statusMenuController.popUpFromTaskbar(with: event, in: view)
        }
        coordinator.start()
        let windowLiftAvoidanceController = WindowLiftAvoidanceController(host: coordinator) { [weak self] in
            self?.permissionWatchdogGate.invalidateInFlightProbe()
            self?.permissionCoordinator?.liftDetectedUncertainTrust()
        }
        self.windowLiftAvoidanceController = windowLiftAvoidanceController
        // 창 회피 타이머가 켜지기 전에 저장된 활성화 여부를 반영.
        windowLiftAvoidanceController.setEnabledBySetting(
            settingsStore.windowLiftEnabled,
            generalWindowsEnabled: settingsStore.generalWindowLiftEnabled
        )
        // 발행 시점에는 저장소에 이전 값이 있으므로 전달받은 값을 사용. 권한 복구 중에는 컨트롤러가 해제될 수 있음.
        windowLiftSettingSubscription = settingsStore.$windowLiftEnabled
            .combineLatest(settingsStore.$generalWindowLiftEnabled)
            .debounce(for: .zero, scheduler: DispatchQueue.main)
            .removeDuplicates { $0.0 == $1.0 && $0.1 == $1.1 }
            .sink { [weak self] enabled, generalEnabled in
                self?.windowLiftAvoidanceController?.setEnabledBySetting(
                    enabled,
                    generalWindowsEnabled: generalEnabled
                )
            }
        badgeStore.start()
        // 探针结论（2026-07-06,阶段0探针3）：访达窗口 AX 属性表虽列有 AXDocument 但恒无值
        // （kAXErrorNoValue），AXProxy/AXTitleUIElement 也只有文件夹名无路径——「拖任务条访达
        // 窗口图标固定文件夹」不可行,已按预案砍掉,拖入固定区只走真实文件 URL（系统拖放）。
    }

    /// 사용자 일시 정지는 권한 복구와 구분. 설정 창을 열어 둔 채 감시·패널·단축키 중단.
    private func changeActivation(_ enabled: Bool) async throws {
        guard terminationTask == nil else { throw CancellationError() }
        if enabled {
            guard cachedAccessibilityTrusted, await permissionService.queryTrust() else { throw CancellationError() }
            if let controller = windowLiftAvoidanceController {
                await controller.stopAndRestore()
                guard cachedAccessibilityTrusted, terminationTask == nil, await permissionService.queryTrust() else {
                    throw CancellationError()
                }
                windowLiftAvoidanceController = nil
            }
            if let error = await settingsCoordinator.resumeNativeDockSession() { throw error }
            guard cachedAccessibilityTrusted, terminationTask == nil else {
                _ = await settingsCoordinator.finishNativeDockSession()
                throw CancellationError()
            }
            hotKeysReleased = false
            let shortcut = settingsStore.edgeToggleShortcut.map(GlobalHotKeyShortcut.init(stored:)) ?? .edgeAutoHideMode
            let edgeStatus = edgeToggleHotKey?.update(shortcut: shortcut)
            let startStatus = updateStartMenuHotKey(
                settingsStore.startMenuShortcut.map(GlobalHotKeyShortcut.init(startMenu:))
            )
            guard edgeStatus == .registered, startStatus == .registered else {
                releaseHotKey()
                _ = await settingsCoordinator.finishNativeDockSession()
                throw NSError(
                    domain: "TaskbarActivation",
                    code: 1,
                    userInfo: [
                        NSLocalizedDescriptionKey: String(
                            localized:
                                "A shortcut is in use by another app. Change it in settings and try enabling again."
                        )
                    ]
                )
            }
            startTaskbarRuntime()
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.settingsCoordinator.waitForActivationChange()
                self.presentWelcomeGuideIfNeeded()
            }
        } else {
            releaseHotKey()
            closeWelcomeWindow()
            windowLiftAvoidanceController?.beginPermissionUncertainty()
            stopTaskbarRuntime()
            let controller = windowLiftAvoidanceController
            async let dockError = settingsCoordinator.finishNativeDockSession()
            if cachedAccessibilityTrusted, await permissionService.queryTrust() {
                await controller?.stopAndRestore()
                windowLiftAvoidanceController = nil
            }
            if let error = await dockError { throw error }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(nil)
        return false
    }

    /// 设置窗口的存在前提是「任务条正常在跑」。
    ///
    /// 临时副本、还没授权、以及权限丢失后的恢复态，此刻用户唯一该做的事都是处理引导窗口——
    /// 这时再开一个完整设置面，只会盖在引导窗口上，而且里面的开关全都作用于一条根本没起来的
    /// 任务条（少数派用户 2026-08-03 反馈的正是这个自相矛盾的画面）。所以一律改为把引导窗口置前。
    @objc func openSettings(_ sender: Any?) {
        guard let permissionCoordinator else { return }
        if permissionCoordinator.presentation != nil {
            showPermissionWindow()
            return
        }
        guard hasStartedApp else { return }
        for unit in panelCoordinator?.units ?? [] { unit.coordinator.closeStartMenu() }
        settingsWindowController.present()
    }

    func exportDebugSnapshot() {
        runtime.exportDebugSnapshot()
    }

    func showDebugConsole() {
        if let existing = debugWindow {
            existing.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "任务条调试台"
        window.contentView = NSHostingView(
            rootView: DebugConsoleView()
                .environmentObject(runtime)
                .environmentObject(runtime.debugState)
        )
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        debugWindow = window
    }

    /// 主线程卡顿探针：只在 `DOCK_HOVER_TRACE=1` 时才装（`HoverTrace.isEnabled` 是常量，
    /// 关闭时这个计时器根本不创建，日常一分钱开销都没有）。
    ///
    /// 8ms 一次、跑在 `.common`——**必须是 `.common`**，否则菜单/拖拽期间它自己先停了，
    /// 而那正是最想量的时段。
    private func startMainLoopStallProbeIfTracing() {
        guard HoverTrace.isEnabled else { return }
        // 计时器回调是 Sendable 闭包，不能直接改捕获的 var；装进一个只在主线程用的盒子。
        let clock = StallProbeClock(expected: CACurrentMediaTime() + 0.008)
        let timer = Timer(timeInterval: 0.008, repeats: true) { _ in
            let now = CACurrentMediaTime()
            HoverTrace.mainLoopStall(lateMs: (now - clock.expected) * 1000)
            clock.expected = now + 0.008
        }
        RunLoop.main.add(timer, forMode: .common)
        mainLoopStallProbe = timer
    }

}

// MARK: - 权限状态机的副作用执行

extension AppDelegate: PermissionEffectHandler {
    func startApp() {
        guard !hasStartedApp else { return }
        hasStartedApp = true
        cachedAccessibilityTrusted = true
        settingsCoordinator.activationHandler = { [weak self] enabled in
            guard let self else { throw CancellationError() }
            try await self.changeActivation(enabled)
        }
        if settingsStore.isEnabled { startTaskbarRuntime() } else { releaseHotKey() }
        presentWelcomeGuideIfNeeded()
    }

    func setActivationPolicy(_ policy: PermissionActivationPolicy) {
        switch policy {
        case .accessory:
            NSApp.setActivationPolicy(.accessory)
        case .regular:
            // 没有权限时任务条不会创建任何面板，保持 accessory 会让用户只能看到一个
            // 不一定明显的状态栏图标；先用普通应用策略把引导窗口带到前台。
            NSApp.setActivationPolicy(.regular)
        }
    }

    func showGuideWindow() { showPermissionWindow() }
    func updateGuideWindow() { resizePermissionWindowToFit() }
    func closeGuideWindow() { closePermissionWindow() }

    func openAccessibilitySettings() {
        guard let url = AccessibilitySettingsLink.url else { return }
        NSWorkspace.shared.open(url)
    }

    func openApplicationsFolder() {
        NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications", isDirectory: true))
    }

    func releaseHotKey() {
        hotKeysReleased = true
        edgeToggleHotKey?.stop()
        startMenuHotKey?.stop()
    }

    func registerHotKey() {
        guard settingsStore.isEnabled else { return }
        hotKeysReleased = false
        guard !isRecordingHotKey else { return }
        _ = edgeToggleHotKey?.start()
        _ = startMenuHotKey?.start()
    }

    /// 기록 종료 시 현재 모니터의 조합을 복원하며 권한 복구·종료 중에는 재등록하지 않음.
    private func setHotKeyRecording(_ isRecording: Bool) {
        isRecordingHotKey = isRecording
        if isRecording {
            edgeToggleHotKey?.stop()
            startMenuHotKey?.stop()
        } else if !hotKeysReleased {
            _ = edgeToggleHotKey?.start()
            _ = startMenuHotKey?.start()
        }
    }

    /// 설정이 없는 동안은 모니터도 만들지 않고, 등록에 성공한 시작 메뉴 조합만 유지.
    private func updateStartMenuHotKey(_ shortcut: GlobalHotKeyShortcut?) -> GlobalHotKeyMonitor.RegistrationStatus {
        guard let shortcut else {
            startMenuHotKey?.stop()
            startMenuHotKey = nil
            return .registered
        }
        guard edgeToggleHotKey != nil, !hotKeysReleased, !isRecordingHotKey else { return .monitorUnavailable }
        if let startMenuHotKey { return startMenuHotKey.update(shortcut: shortcut) }
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut) { [weak self] in
            self?.panelCoordinator?.toggleStartMenu()
        }
        let status = monitor.start()
        if status == .registered { startMenuHotKey = monitor }
        return status
    }

    func terminateSelf() { NSApp.terminate(nil) }

    // MARK: 运行期恢复

    /// 5 秒一采样。防抖判定在纯 `PermissionLossDetector` 里，这里只负责喂数据。
    /// 注意这**不是**窗口快照的保护机制——那个由 `WindowLiftAvoidanceController`
    /// 自己在轮询里自检；有会话/待还原状态时仍是 0.2 秒，空闲无快照时才降到 1 秒。
    func startWatchdog() {
        stopWatchdog()
        permissionWatchdogGate.start()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.schedulePermissionProbe()
            }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        permissionWatchdogTimer = timer
    }

    func stopWatchdog() {
        permissionWatchdogTimer?.invalidate()
        permissionWatchdogTimer = nil
        permissionWatchdogGate.stop()
    }

    private func schedulePermissionProbe() {
        guard let generation = permissionWatchdogGate.beginProbe() else { return }
        Task { [weak self, permissionService] in
            let trusted = await permissionService.queryTrust()
            guard let self, self.permissionWatchdogGate.completeProbe(generation: generation) else { return }
            self.cachedAccessibilityTrusted = trusted
            self.permissionCoordinator?.sampleTrust(trusted)
        }
    }

    func freezeLiftSnapshots() {
        windowLiftAvoidanceController?.beginPermissionUncertainty()
    }

    func unfreezeLiftSnapshots() {
        guard settingsStore.isEnabled, !settingsCoordinator.isChangingActivation else { return }
        windowLiftAvoidanceController?.endPermissionUncertainty()
    }

    func suspendPanelsAndStores() {
        // 设置窗口也要一起收：权限一丢任务条整条被拆掉，留着一扇改任务条外观的窗
        // 既没有意义，也会挡住紧接着弹出的恢复引导。
        settingsWindowController.close()
        // 欢迎引导同理，而且更刺眼：任务条已经没了，屏幕上还留着一扇教你怎么配置它的窗。
        closeWelcomeWindow()
        stopTaskbarRuntime()
    }

    private func stopTaskbarRuntime() {
        windowLiftSettingSubscription = nil
        badgeSubscriptions.removeAll()
        runtime.onToggleStartMenu = nil
        panelCoordinator?.suspendAndRelease()
        panelCoordinator?.overlaySpaceHost?.tearDown()
        panelCoordinator = nil
        badgeStore.stop()
        startMenuHistorySubscription = nil
        recentAppStore.stop()
        startMenuCatalog.stop()
        runtime.stop()
        runningApplicationStore.stop()
    }

    /// 작업표시줄이 사라지는 동안 시스템 Dock을 복원. 종료와 겹치면 같은 작업 공유.
    func restoreSystemDock() {
        Task { [settingsCoordinator] in
            if let error = await settingsCoordinator.finishNativeDockSession() {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "native-dock")
                    .error("권한 상실 후 Dock 복원 실패: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// 권한이 회복된 뒤 보존한 창 위치 복원을 시도.
    func restoreLiftedWindows(episode: UInt64) async {
        await windowLiftAvoidanceController?.restoreAndStopForPermissionRecovery()
        windowLiftAvoidanceController = nil
    }

    func launchNewInstance(episode: UInt64) async -> Result<Void, Error> {
        let configuration = NSWorkspace.OpenConfiguration()
        // 这里制造第二个实例是**故意**的：新实例的 terminateOtherInstances() 会来收掉本实例。
        // 和「build_and_run.sh 里禁用 open -n」那条护栏不是一回事——那条禁的是构建脚本
        // 不等旧进程退出就凭空多开一份，制造出两条一模一样的任务条。
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        let url = Bundle.main.bundleURL

        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                // 这个 completion 在并发队列上回调。这里只 resume，
                // 后续动状态机 / 热键 / 界面的活儿都在协调器的 @MainActor Task 里做。
                if let error {
                    continuation.resume(returning: .failure(error))
                } else {
                    continuation.resume(returning: .success(()))
                }
            }
        }
    }
}

extension AppDelegate: NSWindowDelegate {
    /// 用户直接叉掉欢迎引导，等同「以后再说」——**照样要记成已看过**，
    /// 否则叉一次、下次启动又弹一次。
    ///
    /// 程序主动关窗那条路（`closeWelcomeWindow()`）不会走到这里：它先把 `welcomeWindow`
    /// 置 nil、把 delegate 摘掉，然后才 `close()`。所以这个回调只代表「用户自己关的」，
    /// 不会和 `applyWelcomeSelection(_:)` / `dismissWelcomeGuide()` 重复标记。
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === welcomeWindow else { return }
        welcomeWindow = nil
        window.delegate = nil
        settingsStore.finishWelcomeGuide(theme: nil, dockGuide: welcomeDockGuide)
    }
}

/// 主循环卡顿探针的时钟（只在主线程的定时器回调里读写；`@unchecked` 因为 Timer 闭包要求 Sendable）。
private final class StallProbeClock: @unchecked Sendable {
    var expected: CFTimeInterval
    init(expected: CFTimeInterval) { self.expected = expected }
}

extension AppearanceMode {
    fileprivate var nsAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
