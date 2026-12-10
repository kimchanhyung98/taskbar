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

    /// 다른 저장소의 초기화가 기본 설정을 쓰기 전에 기존 설치 여부를 판별하도록 첫 번째로 보관.
    private let installLineage = InstallLineage.capture()
    private let inventoryLog = WindowInventoryAnomalyLog()
    /// 창의 화면 귀속 판정과 작업표시줄의 화면별 필터가 같은 화면 목록을 공유.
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
                appVersion: self.settingsCoordinator.versionTitle,
                includeTitles: includesTitles,
                completion: completion
            )
        },
        onShowDebugConsole: { [weak self] in self?.showDebugConsole() },
        onExportDebugSnapshot: { [weak self] in self?.exportDebugSnapshot() }
    )
    /// 권한 안내 중에도 단축키가 동작하도록 설정 저장소를 직접 사용.
    private var edgeToggleHotKey: GlobalHotKeyMonitor?
    private var startMenuHotKey: GlobalHotKeyMonitor?
    private var hotKeyHandoff: AnyCancellable?
    private var hotKeysReleased = false
    private var isRecordingHotKey = false
    private var terminationTask: Task<Void, Never>?
    private var debugWindow: NSWindow?
    /// 호버 추적을 켠 경우에만 사용하는 메인 루프 측정 타이머.
    private var mainLoopStallProbe: Timer?
    private var permissionWindow: NSWindow?
    private var permissionHostingView: NSHostingView<PermissionOnboardingWindowContent>?
    private var welcomeWindow: NSWindow?
    private var welcomeDockGuide: WelcomeGuideDecision.Outcome = .present
    private var workspaceObservers: [NSObjectProtocol] = []
    private var badgeSubscriptions: Set<AnyCancellable> = []
    private var startMenuHistorySubscription: AnyCancellable?
    private var windowLiftSettingSubscription: AnyCancellable?
    /// 안내 창에도 같은 외관을 적용하므로 작업표시줄 구독을 해제한 뒤에도 프로세스 종료까지 유지.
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
        onShowSettings: { [weak self] in self?.openSettings(nil) },
        onMenuVisibilityChanged: { [weak self] isOpen in
            self?.panelCoordinator?.setTaskbarMenuOpen(isOpen)
        },
        onQuit: { NSApp.terminate(nil) }
    )

    /// 신규 설치 기본값과 앱 외관을 먼저 준비하고 실행 위치·권한에 따라 작업표시줄 또는 안내 창으로 분기.
    func applicationDidFinishLaunching(_ notification: Notification) {
        // 백그라운드 실행 중에도 로그를 한 줄씩 기록.
        setvbuf(stdout, nil, _IOLBF, 0)
        telemetry.start()

        startMainLoopStallProbeIfTracing()

        let isFreshInstall = installLineage == .pristine
        // 새 설치에만 테마·고정 앱 초기값 적용. 기존 사용자의 설정은 변경하지 않음.
        if isFreshInstall {
            settingsStore.prepareThemeForFreshInstall(lineage: installLineage)
            keptAppStore.seedSystemAppLauncherForFreshInstall(lineage: installLineage) {
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) != nil
            }
        }

        // 권한 안내 창부터 작업표시줄까지 같은 앱 외관을 상속.
        appearanceSubscription = settingsStore.$appearanceMode
            .sink { NSApp.appearance = $0.nsAppearance }

        // 디스크 이미지의 임시 복사본이 설치본을 종료하거나 단축키를 선점하지 않도록 실행 위치를 먼저 확인.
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

    /// 실행 위치와 최초 권한 결과가 준비되면 해당 사본의 단축키·안내·런타임 시작.
    private func finishLaunch(location: AppInstallLocation, trusted: Bool) {
        cachedAccessibilityTrusted = trusted
        logPermissionLaunch(installLocation: location, isTrusted: trusted)

        if !location.isTransient {
            let previousInstances = terminateOtherInstances()
            Task { @MainActor [weak self] in
                guard let self else { return }
                let error = await self.settingsCoordinator.startNativeDockSession(
                    reapplyRequestedDelay: trusted && self.settingsStore.isEnabled,
                    recovering: {
                        guard let currentID = Bundle.main.bundleIdentifier, TaskbarIdentity.isAppBundleID(currentID)
                        else {
                            return []
                        }
                        return try [TaskbarIdentity.releaseID, TaskbarIdentity.debugID]
                            .filter { $0 != currentID }
                            .map { identifier in
                                guard let defaults = UserDefaults(suiteName: identifier), defaults.synchronize() else {
                                    throw CocoaError(.fileReadUnknown)
                                }
                                return NativeDockPreferencesService(defaults: defaults)
                            }
                    },
                    after: {
                        let deadline = ProcessInfo.processInfo.systemUptime + 5
                        // 이전 인스턴스가 Dock 복원을 마친 뒤 현재 세션의 기준값을 읽도록 대기.
                        while previousInstances.contains(where: { !$0.isTerminated }) {
                            guard ProcessInfo.processInfo.systemUptime < deadline else { throw CancellationError() }
                            try await Task.sleep(nanoseconds: 100_000_000)
                        }
                    }
                )
                if let error {
                    Logger(subsystem: TaskbarIdentity.bundleID, category: "native-dock")
                        .error("Dock 시작 설정 복구 실패: \(error.localizedDescription, privacy: .public)")
                }
                self.isNativeDockSessionReady = true
                self.finishNativeDockStartupAfterPermission()
            }

            // 상태 메뉴가 단축키 등록 결과를 읽으므로 메뉴 생성 전에 등록.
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
                    .warning("작업표시줄 표시 전환 단축키 등록 실패: \(String(describing: hotKeyStatus), privacy: .public)")
            }

            if let stored = settingsStore.startMenuShortcut,
                case .failure(let error) = settingsCoordinator.applyStartMenuShortcut(stored)
            {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "hotkey")
                    .warning("시작 메뉴 단축키 등록 실패: \(String(describing: error), privacy: .public)")
            }
            retryConflictingHotKeys(after: previousInstances)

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

            #if !DEBUG
            // 개발 빌드와 DMG의 임시 사본을 제외하고 정상 설치된 사본에서만 업데이트 시작.
            updateService.start()
            #endif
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

    /// 앱이 다시 활성화되면 5초 권한 확인 주기를 기다리지 않고 현재 상태를 재확인.
    func applicationDidBecomeActive(_ notification: Notification) {
        permissionCoordinator?.applicationDidBecomeActive()
        if !installLocation.isTransient {
            Task { @MainActor [weak self] in
                _ = await self?.settingsCoordinator.refreshLaunchAtLoginState()
            }
        }
    }

    /// 실행 위치와 권한 시작 상태를 기록하되 번들 경로는 해시로 보호.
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

    /// 기존 Debug·Release 인스턴스에 먼저 정상 종료를 요청해 창 복원 시간을 보장.
    /// 3초 뒤에도 실행 중인 인스턴스만 강제 종료.
    private func terminateOtherInstances() -> [NSRunningApplication] {
        guard let bundleID = Bundle.main.bundleIdentifier else { return [] }
        let myPID = ProcessInfo.processInfo.processIdentifier
        let identifiers =
            TaskbarIdentity.isAppBundleID(bundleID)
            ? [TaskbarIdentity.releaseID, TaskbarIdentity.debugID] : [bundleID]
        let others = identifiers.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0) }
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
                logger.error("이전 인스턴스가 3초 안에 종료되지 않아 강제 종료합니다. pid=\(app.processIdentifier, privacy: .public)")
                app.forceTerminate()
            }
        }
        return others
    }

    /// Dock 설정과 앱 창 복원을 함께 시작하고 완료된 뒤 AppKit의 지연 종료 요청에 응답.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // 최초 조회 중에는 이 프로세스가 Dock 설정이나 다른 창을 변경하기 전.
        if let launchPermissionCheck {
            launchPermissionCheck.cancel()
            return .terminateNow
        }
        // 창 복원을 기다리는 동안에도 이벤트 루프는 동작하므로 단축키 입력과 권한 복구 작업을 먼저 중단.
        hotKeyHandoff = nil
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

    /// 종료 확정 후 진단 이력을 저장하고 백그라운드 감시와 전용 Space를 해제.
    func applicationWillTerminate(_ notification: Notification) {
        IssueLog.shared.flush()
        telemetry.stop()
        releaseHotKey()
        permissionCoordinator?.terminationRequested()
        windowLiftAvoidanceController?.stop()
        panelCoordinator?.overlaySpaceHost?.tearDown()
        startMenuHistorySubscription = nil
        recentAppStore.stop()
        startMenuCatalog.stop()
        runtime.stop()
    }

    // MARK: - 첫 실행 안내

    /// 런타임 시작과 Dock 세션 준비가 모두 끝나면 최초 권장 설정 안내를 판정.
    private func finishNativeDockStartupAfterPermission() {
        guard hasStartedApp, isNativeDockSessionReady else { return }
        Task { @MainActor [weak self] in
            guard let self, self.cachedAccessibilityTrusted, self.settingsStore.isEnabled,
                self.terminationTask == nil
            else { return }
            if let error = await self.settingsCoordinator.activateNativeDockAfterPermissionGrant() {
                Logger(subsystem: TaskbarIdentity.bundleID, category: "native-dock")
                    .error("권한 승인 후 Dock 설정 적용 실패: \(error.localizedDescription, privacy: .public)")
            }
            self.presentWelcomeGuideIfNeeded()
        }
    }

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
            if dockGuide == .skipAndMarkSeen {
                self.settingsStore.finishWelcomeDockGuide(dockGuide)
            }
            if self.settingsStore.isFirstRunThemePending {
                self.showWelcomeWindow(initialTheme: self.settingsStore.theme, dockGuide: dockGuide)
            } else if dockGuide == .present {
                self.showWelcomeWindow()
            }
        }
    }

    /// 이미 열린 첫 실행 안내 창을 재사용하고 새 창의 높이는 현재 화면의 가용 영역으로 제한.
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

    /// 선택한 권장 설정을 한 번에 적용해 시스템 Dock을 한 번만 재시작.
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

    /// 테마 선택을 건너뛰면 현재 기본값을 유지하고 Dock 안내 종료.
    private func dismissWelcomeGuide() {
        settingsStore.finishWelcomeGuide(theme: nil, dockGuide: welcomeDockGuide)
        closeWelcomeWindow()
    }

    /// 프로그램에서 안내를 닫을 때는 사용자가 직접 닫은 것으로 기록되지 않도록 먼저 delegate 분리.
    private func closeWelcomeWindow() {
        guard let window = welcomeWindow else { return }
        welcomeWindow = nil
        window.delegate = nil
        window.orderOut(nil)
        window.close()
    }

    /// 상태에 따라 길이가 달라지는 권한 안내를 현재 화면의 가용 높이 안에 배치.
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

    /// 권한 안내의 자연 높이를 가용 화면 높이로 제한하고 변경 전 창 중심 유지.
    private func resizePermissionWindowToFit() {
        guard let window = permissionWindow, let coordinator = permissionCoordinator else { return }

        // ScrollView의 바깥 크기 대신 실제 안내 콘텐츠의 자연 높이를 측정.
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
        // 높이를 바꿀 때 창의 중심을 유지.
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

    /// 창·앱 목록과 배지 구독을 연결한 뒤 화면별 패널과 창 회피 컨트롤러 시작.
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
        settingsCoordinator.layoutSessionBeginHandler = { [weak coordinator] kind in
            coordinator?.beginLayoutSession(kind) ?? 0
        }
        settingsCoordinator.layoutSessionEndHandler = { [weak coordinator] token in
            coordinator?.endLayoutSession(token: token)
        }
        settingsCoordinator.layoutSessionAcceptsHandler = { [weak coordinator] token, kind in
            coordinator?.layoutSession.accepts(token, kind: kind) == true
        }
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

    /// Dock 또는 Finder에서 다시 열면 앱을 중복 실행하지 않고 설정 진입점으로 전달.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings(nil)
        return false
    }

    /// 작업표시줄 실행 전에는 설정 요청 시 권한 또는 설치 안내 창을 전면에 표시.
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

    /// 기존 진단 창이 있으면 전면에 표시하고 없을 때만 공유 런타임으로 생성.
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
        window.title = String(localized: "Debug Console")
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

    /// 메뉴와 드래그 중에도 지연을 측정하도록 추적 타이머를 공통 실행 모드에 등록.
    private func startMainLoopStallProbeIfTracing() {
        guard HoverTrace.isEnabled else { return }
        // Sendable 타이머 클로저가 메인 스레드에서만 시계를 갱신.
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

// MARK: - 권한 상태별 처리

extension AppDelegate: PermissionEffectHandler {
    /// 권한 확인 알림이 중복돼도 저장소와 패널은 한 번만 시작.
    func startApp() {
        guard !hasStartedApp else { return }
        hasStartedApp = true
        cachedAccessibilityTrusted = true
        settingsCoordinator.activationHandler = { [weak self] enabled in
            guard let self else { throw CancellationError() }
            try await self.changeActivation(enabled)
        }
        if settingsStore.isEnabled { startTaskbarRuntime() } else { releaseHotKey() }
        finishNativeDockStartupAfterPermission()
    }

    func setActivationPolicy(_ policy: PermissionActivationPolicy) {
        switch policy {
        case .accessory:
            NSApp.setActivationPolicy(.accessory)
        case .regular:
            // 권한 안내를 쉽게 찾을 수 있도록 일반 앱으로 표시.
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

    /// 기존 인스턴스가 종료될 때 최초 등록이 충돌한 단축키만 한 번 재시도.
    private func retryConflictingHotKeys(after previousInstances: [NSRunningApplication]) {
        guard !previousInstances.isEmpty else { return }
        let conflicts = [edgeToggleHotKey, startMenuHotKey].compactMap { $0 }
            .filter(\.hasRegistrationConflict)
            .map { ($0, $0.shortcut) }
        guard !conflicts.isEmpty else { return }
        hotKeyHandoff = Publishers.MergeMany(previousInstances.map { $0.publisher(for: \.isTerminated) })
            .receive(on: DispatchQueue.main)
            .first { _ in previousInstances.allSatisfy(\.isTerminated) }
            .sink { [weak self] _ in
                guard let self else { return }
                let active = self.settingsStore.isEnabled && !self.hotKeysReleased && !self.isRecordingHotKey
                for (monitor, shortcut) in conflicts {
                    guard monitor === self.edgeToggleHotKey || monitor === self.startMenuHotKey else { continue }
                    monitor.previousInstancesDidTerminate(for: shortcut, startImmediately: active)
                }
            }
    }

    /// 시작 메뉴 설정이 없으면 등록을 해제. 저장된 조합의 점유 충돌은 이후 인스턴스 인계를 위해 유지.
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
        if status == .registered
            || (monitor.hasRegistrationConflict
                && shortcut == settingsStore.startMenuShortcut.map(GlobalHotKeyShortcut.init(startMenu:)))
        {
            startMenuHotKey = monitor
        }
        return status
    }

    func terminateSelf() { NSApp.terminate(nil) }

    // MARK: - 권한 복구

    /// 5초 간격으로 권한 상태를 확인. 창 위치 복원용 스냅샷은 창 회피 컨트롤러가 별도로 관리.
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

    /// 권한 조회는 직렬 큐에서 실행하고 감시를 중단하기 전 세대의 결과는 폐기.
    private func schedulePermissionProbe() {
        guard let generation = permissionWatchdogGate.beginProbe() else { return }
        Task { [weak self, permissionService] in
            let trusted = await permissionService.queryTrust()
            guard let self, self.permissionWatchdogGate.completeProbe(generation: generation) else { return }
            self.cachedAccessibilityTrusted = trusted
            self.permissionCoordinator?.sampleTrust(trusted)
        }
    }

    /// 권한이 불확실한 동안 기존 창 복원 좌표를 유지.
    func freezeLiftSnapshots() {
        windowLiftAvoidanceController?.beginPermissionUncertainty()
    }

    func unfreezeLiftSnapshots() {
        guard settingsStore.isEnabled, !settingsCoordinator.isChangingActivation else { return }
        windowLiftAvoidanceController?.endPermissionUncertainty()
    }

    /// 권한 회복 중에는 창 위치 복원에 필요한 컨트롤러를 남기고 패널과 데이터 구독 해제.
    func suspendPanelsAndStores() {
        settingsWindowController.close()
        // 권한 복구를 위해 작업표시줄을 중단할 때 Dock 설정 안내도 닫음.
        closeWelcomeWindow()
        stopTaskbarRuntime()
    }

    private func stopTaskbarRuntime() {
        windowLiftSettingSubscription = nil
        badgeSubscriptions.removeAll()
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

    /// 새 프로세스를 명시적으로 열고 성공·실패를 권한 복구 절차에 반환.
    func launchNewInstance(episode: UInt64) async -> Result<Void, Error> {
        let configuration = NSWorkspace.OpenConfiguration()
        // 새 인스턴스가 기존 인스턴스를 종료하고 복구된 권한으로 작업표시줄을 시작.
        configuration.createsNewApplicationInstance = true
        configuration.activates = true
        let url = Bundle.main.bundleURL

        return await withCheckedContinuation { continuation in
            NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, error in
                // 상태 및 UI 갱신은 대기 중인 메인 액터에서 처리.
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
    /// 사용자가 직접 닫은 안내 창만 읽음으로 표시. 프로그램에서 닫을 때는 delegate를 먼저 해제.
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === welcomeWindow else { return }
        welcomeWindow = nil
        window.delegate = nil
        settingsStore.finishWelcomeGuide(theme: nil, dockGuide: welcomeDockGuide)
    }
}

/// 메인 스레드의 타이머에서만 읽고 쓰는 지연 측정 기준 시각.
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
