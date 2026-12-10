import Carbon.HIToolbox
import Combine
import SwiftUI
import XCTest

@MainActor
final class SettingsCoordinatorTests: XCTestCase {
    func testOnlyExplicitDockResetReplacesStartMenuPinsAndDisplayOrder() throws {
        let suite = "ThemePinResetTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var dockIDs: [String]? = ["example.first", "example.second"]
        let pins = DrawerStore(defaults: defaults) {
            dockIDs?.map { ["tile-type": "file-tile", "tile-data": ["bundle-identifier": $0]] }
        }
        let store = AppSettingsStore(defaults: defaults)
        let coordinator = SettingsCoordinator(
            store: store,
            drawerStore: pins,
            launchAtLoginService: LaunchServiceStub(state: .off),
            nativeDockPreferencesService: NativeDockServiceStub(),
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered }
        )
        XCTAssertEqual(pins.bundleIDs, dockIDs)
        pins.add("example.custom")
        pins.move("example.custom", to: "example.first")

        try coordinator.applyTheme(.windows10).get()
        XCTAssertEqual(pins.bundleIDs, ["example.custom", "example.first", "example.second"])
        XCTAssertEqual(defaults.stringArray(forKey: "drawerDisplayOrder"), pins.bundleIDs)
        store.setDockPanelHeight(DockPanelHeight(clamping: 47))

        // 조회 실패 시 사용자가 정한 고정 목록과 표시 순서 보존.
        dockIDs = nil
        try coordinator.resetTaskbarSettings().get()
        XCTAssertEqual(pins.bundleIDs, ["example.custom", "example.first", "example.second"])
        XCTAssertEqual(store.theme, .windows10)
        XCTAssertEqual(store.dockPanelHeight.points, 30)

        // 초기화할 때마다 최신 Dock 순서로 교체하고 재실행 후에도 같은 순서 사용.
        dockIDs = ["example.second", "example.first", "example.new"]
        try coordinator.resetTaskbarSettings().get()
        XCTAssertEqual(pins.bundleIDs, dockIDs)
        XCTAssertEqual(defaults.stringArray(forKey: "drawerDisplayOrder"), dockIDs)
        XCTAssertEqual(DrawerStore(defaults: defaults) { nil }.bundleIDs, dockIDs)

        dockIDs = []
        try coordinator.resetTaskbarSettings().get()
        XCTAssertTrue(pins.bundleIDs.isEmpty)
        XCTAssertEqual(defaults.stringArray(forKey: "drawerDisplayOrder"), [])

        dockIDs = ["example.new"]
        try coordinator.resetTaskbarSettings().get()
        XCTAssertEqual(pins.bundleIDs, dockIDs)
    }

    func testSettingsResetDoesNotReregisterAnAlreadyDefaultShortcut() {
        let store = makeStore()
        store.setTaskbarTransparency(80)
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { _ in
                XCTFail("the default shortcut is already registered")
                return .registrationFailed(-9878)
            }
        )

        guard case .success = coordinator.resetTaskbarSettings() else { return XCTFail("reset failed") }
        XCTAssertEqual(store.taskbarTransparency, 50)
    }

    func testRejectedFirstRunDockHideDoesNotRunAfterPermissionGrantAndRestart() async {
        let suite = "test.welcome.deferredDock.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        let initial = NativeDockServiceStub()
        let coordinator = makeCoordinator(store: store, native: initial)
        let startup = await coordinator.startNativeDockSession(reapplyRequestedDelay: false)
        XCTAssertNil(startup)
        XCTAssertEqual(initial.events, ["restore"])
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)

        store.finishWelcomeGuide(theme: .windows10, dockGuide: .present, hidesDock: false)

        let restarted = AppSettingsStore(defaults: defaults)
        let next = NativeDockServiceStub()
        let result = await makeCoordinator(store: restarted, native: next).startNativeDockSession()
        XCTAssertNil(result)
        XCTAssertNil(restarted.nativeDockRequestedDelay)
        XCTAssertEqual(next.events, ["restore"])
    }

    func testThemeOnlyWelcomeDoesNotChangeAnAlreadyHiddenDockOnNextLaunch() async {
        let suite = "test.welcome.alreadyHiddenDock.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        store.prepareThemeForFreshInstall(lineage: .pristine)
        let decision = WelcomeGuideDecision.evaluate(
            hasSeenWelcome: store.hasSeenWelcome,
            canWriteDockPreferences: true,
            dockAutohideEnabled: true
        )
        store.finishWelcomeGuide(theme: nil, dockGuide: decision)

        let restarted = AppSettingsStore(defaults: defaults)
        let dock = NativeDockServiceStub()
        let error = await makeCoordinator(store: restarted, native: dock).startNativeDockSession()
        XCTAssertNil(error)
        XCTAssertEqual(dock.events, ["restore"])
    }

    func testSettingsResetShortcutConflictDoesNotPartiallyResetOtherSettings() {
        let store = makeStore()
        let custom = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        store.setEdgeToggleShortcut(custom)
        store.setDockPanelHeight(DockPanelHeight(clamping: 44))
        store.setGeneralWindowLiftEnabled(true)
        store.setGroupTasksByApp(true)
        let coordinator = makeCoordinator(store: store, hotKeys: { _ in .registrationFailed(-9878) })

        guard case .failure(.registrationFailed) = coordinator.resetTaskbarSettings() else {
            return XCTFail("registration failure must be reported")
        }

        XCTAssertEqual(store.edgeToggleShortcut, custom)
        XCTAssertEqual(store.dockPanelHeight.points, 44)
        XCTAssertTrue(store.generalWindowLiftEnabled)
        XCTAssertTrue(store.groupTasksByApp)
    }

    func testSettingsResetRegistersDefaultShortcutAndLeavesExternalServicesUntouched() {
        let store = makeStore(launchAtLogin: true, nativeDelay: 2.0)
        store.setEdgeToggleShortcut(
            StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        )
        store.setTitleFontSize(16)
        store.setNativeDockRequestedDelay(AppSettingsStore.neverWakeDelay)
        let native = NativeDockServiceStub()
        let launch = LaunchServiceStub(state: .on)
        let updates = UpdateControlStub()
        updates.automaticallyChecksForUpdates = false
        updates.automaticallyDownloadsUpdates = false
        updates.receivesBetaUpdates = true
        var shortcuts: [GlobalHotKeyShortcut] = []
        let coordinator = makeCoordinator(
            store: store,
            launch: launch,
            native: native,
            updates: updates,
            hotKeys: {
                shortcuts.append($0)
                return .registered
            }
        )
        var endedEditing = false
        coordinator.layoutSessionEndHandler = { token in
            XCTAssertNil(token)
            endedEditing = true
        }

        guard case .success = coordinator.resetTaskbarSettings() else { return XCTFail("reset failed") }

        XCTAssertEqual(shortcuts, [.edgeAutoHideMode])
        XCTAssertNil(store.edgeToggleShortcut)
        XCTAssertEqual(store.titleFontSize, 12)
        XCTAssertTrue(endedEditing)
        XCTAssertTrue(native.events.isEmpty)
        XCTAssertTrue(native.appliedDelays.isEmpty)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 2.0)
        XCTAssertEqual(launch.state, .on)
        XCTAssertTrue(store.launchAtLogin)
        XCTAssertFalse(updates.automaticallyChecksForUpdates)
        XCTAssertFalse(updates.automaticallyDownloadsUpdates)
        XCTAssertTrue(updates.receivesBetaUpdates)
    }

    func testThemeSwitchRestoresConflictingStartMenuRegistrationWhenDefaultKeyTransferFails() {
        let store = makeStore()
        let edge = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        let defaultEdge = GlobalHotKeyShortcut.edgeAutoHideMode
        let start = StoredHotKeyShortcut(
            keyCode: defaultEdge.keyCode,
            carbonModifiers: defaultEdge.carbonModifiers,
            glyphs: defaultEdge.displayGlyphs
        )
        store.setEdgeToggleShortcut(edge)
        store.setStartMenuShortcut(start)
        var startCalls: [GlobalHotKeyShortcut?] = []
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { _ in .registrationFailed(-9878) },
            startMenuHotKeys: { shortcut in
                startCalls.append(shortcut)
                return .registered
            }
        )

        XCTAssertThrowsError(try coordinator.applyTheme(.windows10).get())
        XCTAssertEqual(startCalls, [nil, GlobalHotKeyShortcut(startMenu: start)])
        XCTAssertEqual(store.edgeToggleShortcut, edge)
        XCTAssertEqual(store.startMenuShortcut, start)
        XCTAssertEqual(store.theme, .windows11)
    }

    func testThemeSwitchKeepsUnrelatedStartMenuRegistrationWhenDefaultAutoHideRegistrationFails() {
        let store = makeStore()
        let edge = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        let start = StoredHotKeyShortcut(keyCode: 37, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘L")
        store.setEdgeToggleShortcut(edge)
        store.setStartMenuShortcut(start)
        store.setTitleFontSize(16)
        var activeStart: GlobalHotKeyShortcut? = GlobalHotKeyShortcut(startMenu: start)
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { _ in .registrationFailed(-9878) },
            startMenuHotKeys: { target in
                guard target == nil else { return .registrationFailed(-9878) }
                activeStart = nil
                return .registered
            }
        )

        XCTAssertThrowsError(try coordinator.applyTheme(.windows10).get()) {
            XCTAssertEqual($0 as? HotKeyChangeError, .registrationFailed)
        }

        XCTAssertEqual(activeStart, GlobalHotKeyShortcut(startMenu: start))
        XCTAssertEqual(store.edgeToggleShortcut, edge)
        XCTAssertEqual(store.startMenuShortcut, start)
        XCTAssertEqual(store.titleFontSize, 16)
        XCTAssertEqual(store.theme, .windows11)
    }

    func testSettingsResetReleasesStartMenuBeforeRestoringConflictingDefaultAutoHideShortcut() throws {
        let store = makeStore()
        store.setEdgeToggleShortcut(
            StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        )
        let edgeDefault = GlobalHotKeyShortcut.edgeAutoHideMode
        store.setStartMenuShortcut(
            StoredHotKeyShortcut(
                keyCode: edgeDefault.keyCode,
                carbonModifiers: edgeDefault.carbonModifiers,
                glyphs: edgeDefault.displayGlyphs
            )
        )
        var calls: [String] = []
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { target in
                XCTAssertEqual(target, edgeDefault)
                calls.append("edge default")
                return .registered
            },
            startMenuHotKeys: { target in
                XCTAssertNil(target)
                calls.append("remove start")
                return .registered
            }
        )

        try coordinator.resetTaskbarSettings().get()

        XCTAssertEqual(calls, ["remove start", "edge default"])
        XCTAssertNil(store.edgeToggleShortcut)
        XCTAssertNil(store.startMenuShortcut)
    }

    func testThemeRestoreAppliesHeightAndScreenPlacementInOneLayoutUpdate() throws {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        store.setTaskbarScreenPlacement(.mainDisplay)
        store.setDockPanelHeight(DockPanelHeight(clamping: 27))
        store.setWindowLabelWidth(WindowLabelWidth(clamping: 209))
        var transactions = 0
        store.layoutChangeHandler = { _, apply in
            XCTFail("A preset must not lay out its individual slider changes")
            apply()
        }
        store.themeLayoutHandler = { apply in
            transactions += 1
            XCTAssertEqual(store.taskbarScreenPlacement, .mainDisplay)
            apply()
            XCTAssertEqual(store.taskbarScreenPlacement, .allScreens)
            XCTAssertEqual(store.dockPanelHeight.points, 40)
            XCTAssertEqual(store.windowLabelWidth, .default)
            XCTAssertFalse(store.isApplyingThemeLayout)
        }
        try coordinator.applyTheme(.windows11).get()
        XCTAssertEqual(transactions, 1)
    }

    func testClearAppHistoryPreservesPinnedAppsAndRecordingPreference() {
        let suite = "SettingsCoordinatorHistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(["start.pin"], forKey: "drawerBundleIDs")
        defaults.set(["taskbar.pin"], forKey: KeptAppStore.defaultsKey)
        defaults.set(["recent.app"], forKey: "startMenuRecentBundleIDs")
        defaults.set(Data([1, 2, 3]), forKey: FrequentAppUsage.storageKey)
        let store = AppSettingsStore(defaults: defaults)
        store.setRecordsAppUsage(false)
        let recent = RecentAppStore(defaults: defaults)
        let coordinator = makeCoordinator(store: store, recent: recent)

        coordinator.clearAppHistory()

        XCTAssertTrue(recent.bundleIDs.isEmpty)
        XCTAssertNil(defaults.object(forKey: "startMenuRecentBundleIDs"))
        XCTAssertNil(defaults.object(forKey: FrequentAppUsage.storageKey))
        XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs"), ["start.pin"])
        XCTAssertEqual(defaults.stringArray(forKey: KeptAppStore.defaultsKey), ["taskbar.pin"])
        XCTAssertFalse(AppSettingsStore(defaults: defaults).recordsAppUsage)
        XCTAssertTrue(RecentAppStore(defaults: defaults).bundleIDs.isEmpty)
    }
    /// 실제 제목 뷰와 슬롯 계산을 연결해 설정 변경 직후의 배치 폭 측정.
    private struct WidthProbe: View {
        @ObservedObject var store: AppSettingsStore
        var body: some View {
            WindowChipTitleLabel(
                title: String(repeating: "window title ", count: 20),
                fontSize: CGFloat(store.titleFontSize),
                width: ChipPillMetrics.labelWidth(scale: 1, sizing: store.chipLabelSizing),
                color: .primary
            )
            .frame(
                width: ChipPillMetrics.slotWidth(
                    showsTitle: store.showsTaskTitles,
                    scale: 1,
                    sizing: store.chipLabelSizing
                )
            )
        }
    }

    func testWidthInputsCommitMeasuredSlotWidthBeforeReturning() {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        let session = TaskbarLayoutSession()
        let panel = NonConstrainingPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 100),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        let content = NSHostingView(rootView: WidthProbe(store: store))
        let host = ManualPanelHost(contentView: content, in: panel)
        defer { panel.close() }
        host.layoutContent()
        session.prepare = { _ in host.layoutContent() }
        session.commit = {
            host.layoutContent()
            XCTAssertEqual(host.fittingSize.width, store.windowLabelWidth.points)
        }
        store.layoutChangeHandler = { session.change($0, mutation: $1) }
        coordinator.layoutSessionBeginHandler = { session.begin($0) }
        coordinator.layoutSessionEndHandler = { session.end(token: $0) }
        coordinator.layoutSessionAcceptsHandler = { session.accepts($0, kind: $1) }

        let token = coordinator.beginWindowLabelWidthEditing()
        for width: CGFloat in [100, 180, 260] {
            coordinator.setWindowLabelWidth(WindowLabelWidth(clamping: width), token: token)
            XCTAssertEqual(host.fittingSize.width, width)
        }
        coordinator.endWindowLabelWidthEditing(token: token)

        let slider = WindowLabelWidthSliderView()
        slider.change = { coordinator.setWindowLabelWidth($0, token: $1) }
        slider.doubleValue = 180
        XCTAssertTrue(slider.sendAction(slider.action, to: slider.target))
        XCTAssertEqual(host.fittingSize.width, 180)

        let left = NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: "\u{f702}",
            charactersIgnoringModifiers: "\u{f702}",
            isARepeat: false,
            keyCode: 123
        )!
        slider.keyDown(with: left)
        XCTAssertEqual(store.windowLabelWidth.points, 179)
        XCTAssertEqual(host.fittingSize.width, store.windowLabelWidth.points)

        XCTAssertEqual(host.fittingSize.width, store.windowLabelWidth.points)
        coordinator.setWindowLabelWidth(.default)
        XCTAssertEqual(host.fittingSize.width, 171)
        XCTAssertNil(session.active)
    }

    func testCancelledWidthAndHeightCallbacksCannotMutateSuccessorSessions() {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        let session = TaskbarLayoutSession()
        coordinator.layoutSessionBeginHandler = { session.begin($0) }
        coordinator.layoutSessionEndHandler = { session.end(token: $0) }
        coordinator.layoutSessionAcceptsHandler = { session.accepts($0, kind: $1) }
        let widthToken = coordinator.beginWindowLabelWidthEditing()
        let heightToken = coordinator.beginTaskbarHeightEditing()
        coordinator.setWindowLabelWidth(WindowLabelWidth(clamping: 240), token: widthToken)
        coordinator.endWindowLabelWidthEditing(token: widthToken)
        XCTAssertEqual(store.windowLabelWidth, .default)
        XCTAssertEqual(session.active?.token, heightToken)
        let nextWidthToken = coordinator.beginWindowLabelWidthEditing()
        coordinator.setTaskbarHeight(DockPanelHeight(clamping: 120), token: heightToken)
        coordinator.endTaskbarHeightEditing(token: heightToken)
        XCTAssertEqual(store.dockPanelHeight, .default)
        XCTAssertEqual(session.active?.token, nextWidthToken)
        coordinator.endLayoutEditing()
        coordinator.setWindowLabelWidth(WindowLabelWidth(clamping: 40), token: nextWidthToken)
        XCTAssertEqual(store.windowLabelWidth, .default)
        XCTAssertNil(session.active)
    }

    func testTaskbarHeightCommitReadsTheNewHeightBeforeTheSetterReturns() {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        var committed: [DockPanelHeight] = []
        store.layoutChangeHandler = { _, mutation in
            mutation()
            committed.append(store.dockPanelHeight)
        }

        let heights = [24, 32, 48, 30].map { DockPanelHeight(clamping: CGFloat($0)) }
        for (index, height) in heights.enumerated() {
            coordinator.setTaskbarHeight(height)
            XCTAssertEqual(store.dockPanelHeight, height)
            XCTAssertEqual(committed, Array(heights.prefix(index + 1)))
        }
    }

    func testUnchangedTaskbarHeightDoesNotCommitAgain() {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        var commits = 0
        store.layoutChangeHandler = { _, mutation in
            mutation()
            commits += 1
        }

        coordinator.setTaskbarHeight(store.dockPanelHeight)
        XCTAssertEqual(commits, 0)
        coordinator.setTaskbarHeight(DockPanelHeight(clamping: 80))
        coordinator.setTaskbarHeight(DockPanelHeight(clamping: 80))
        XCTAssertEqual(commits, 1)
    }

    func testTaskbarHeightStillUpdatesWithoutARunningTaskbar() {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        let height = DockPanelHeight(clamping: 63)

        coordinator.setTaskbarHeight(height)

        XCTAssertEqual(store.dockPanelHeight, height)
    }

    func testLaunchStateStartsFromCacheThenRefreshesFromService() async {
        let diagnostics = observeDiagnostics()
        let store = makeStore(launchAtLogin: true)
        let launch = LaunchServiceStub(state: .off)
        let coordinator = makeCoordinator(store: store, launch: launch)

        XCTAssertEqual(coordinator.launchAtLoginState, .on)
        let firstRefreshAccepted = await coordinator.refreshLaunchAtLoginState()
        XCTAssertTrue(firstRefreshAccepted)
        XCTAssertEqual(coordinator.launchAtLoginState, .off)

        launch.state = .requiresApproval
        let secondRefreshAccepted = await coordinator.refreshLaunchAtLoginState()
        XCTAssertTrue(secondRefreshAccepted)
        XCTAssertEqual(coordinator.launchAtLoginState, .requiresApproval)
        XCTAssertTrue(diagnostics.events.isEmpty)
    }

    func testLaunchFailureDoesNotChangeStoredMirror() {
        let diagnostics = observeDiagnostics()
        let store = makeStore(launchAtLogin: false)
        let launch = LaunchServiceStub(state: .off)
        launch.setError = TestError.failed
        let coordinator = makeCoordinator(store: store, launch: launch)

        guard case .failure = coordinator.setLaunchAtLogin(true) else {
            return XCTFail("expected failure")
        }
        XCTAssertFalse(store.launchAtLogin)
        XCTAssertEqual(coordinator.launchAtLoginState, .off)
        XCTAssertEqual(diagnostics.events, [.loginSettingFailed])
    }

    func testLaunchSuccessUpdatesMirrorAndPublishedState() {
        let diagnostics = observeDiagnostics()
        let store = makeStore(launchAtLogin: false)
        let launch = LaunchServiceStub(state: .off)
        launch.stateAfterSet = .on
        let coordinator = makeCoordinator(store: store, launch: launch)

        guard case .success = coordinator.setLaunchAtLogin(true) else {
            return XCTFail("expected success")
        }
        XCTAssertTrue(store.launchAtLogin)
        XCTAssertEqual(coordinator.launchAtLoginState, .on)
        XCTAssertTrue(diagnostics.events.isEmpty)
    }

    func testNativeApplyReadsLivePreviousAndPublishesReadback() async {
        let diagnostics = observeDiagnostics()
        let store = makeStore(nativeDelay: AppSettingsStore.neverHideDelay)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: true, delay: 0.4),
            NativeDockAutohideState(enabled: true, delay: 0.7),
        ])
        let coordinator = makeCoordinator(store: store, native: native)

        let outcome = await coordinator.applyNativeDock(target: 1.0)

        XCTAssertEqual(native.appliedDelays, [1.0])
        XCTAssertEqual(outcome.resolvedDelay, 0.7)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.7)
        XCTAssertTrue(diagnostics.events.isEmpty)
    }

    func testNativeApplyFallsBackToMirrorWhenBothReadsFail() async {
        let store = makeStore(nativeDelay: 0.3)
        let native = NativeDockServiceStub(states: [nil, nil])
        let coordinator = makeCoordinator(store: store, native: native)

        let outcome = await coordinator.applyNativeDock(target: 1.0)

        XCTAssertEqual(outcome.resolvedDelay, 1.0)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 1.0)
    }

    func testNativeFailureAndUnreadableReadbackKeepsLivePrevious() async {
        let diagnostics = observeDiagnostics()
        let store = makeStore(nativeDelay: 0.2)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: true, delay: 0.6),
            nil,
        ])
        native.applyError = TestError.failed
        let coordinator = makeCoordinator(store: store, native: native)

        let outcome = await coordinator.applyNativeDock(target: 1.0)

        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(outcome.resolvedDelay, 0.6)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.6)
        XCTAssertEqual(diagnostics.events, [.nativeDockApplyFailed])
    }

    func testNativeFailureStillUsesReadablePartialResult() async {
        let diagnostics = observeDiagnostics()
        let store = makeStore(nativeDelay: 0.2)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: true, delay: 0.6),
            NativeDockAutohideState(enabled: true, delay: 0.8),
        ])
        native.applyError = TestError.failed
        let coordinator = makeCoordinator(store: store, native: native)

        let outcome = await coordinator.applyNativeDock(target: 1.0)

        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(outcome.resolvedDelay, 0.8)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.8)
        XCTAssertEqual(diagnostics.events, [.nativeDockApplyFailed])
    }

    func testMinimizeOnlyRecommendationsSkipReadbackAndLeaveMirrorAlone() async {
        let store = makeStore(nativeDelay: 0.3)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: true, delay: 0.9),
            NativeDockAutohideState(enabled: true, delay: 0.9),
        ])
        let coordinator = makeCoordinator(store: store, native: native)

        let recommendations = WelcomeGuideSelection(
            hidesDock: false,
            usesScaleMinimizeEffect: true,
            minimizesIntoAppIcon: true
        ).recommendations(hideDelay: AppSettingsStore.neverWakeDelay)
        let outcome = await coordinator.applyNativeDock(recommendations: recommendations)

        XCTAssertEqual(native.appliedRecommendations, [recommendations])
        XCTAssertTrue(native.appliedDelays.isEmpty)
        XCTAssertEqual(native.states.count, 2, "최소화 설정만 바꾸면 시스템 자동 숨기기 상태를 조회하지 않아야 합니다.")
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.resolvedDelay, 0.3)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.3)
    }

    func testFullRecommendationsWriteEverythingAndStillResolveMirror() async {
        let store = makeStore(nativeDelay: AppSettingsStore.neverHideDelay)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: false, delay: nil),
            NativeDockAutohideState(enabled: true, delay: 999.0),
        ])
        let coordinator = makeCoordinator(store: store, native: native)

        let recommendations = WelcomeGuideSelection.recommended
            .recommendations(hideDelay: AppSettingsStore.neverWakeDelay)
        let outcome = await coordinator.applyNativeDock(recommendations: recommendations)

        XCTAssertEqual(native.appliedRecommendations, [recommendations])
        XCTAssertEqual(recommendations.autoHideDelay, AppSettingsStore.neverWakeDelay)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(outcome.resolvedDelay, AppSettingsStore.neverWakeDelay)
        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.neverWakeDelay)
    }

    func testSandboxUnavailableDoesNotWriteOrChangeMirror() async {
        let diagnostics = observeDiagnostics()
        let store = makeStore(nativeDelay: 0.5)
        let native = NativeDockServiceStub(isAvailable: false)
        let coordinator = makeCoordinator(store: store, native: native)

        let outcome = await coordinator.applyNativeDock(target: 1.0)

        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(outcome.resolvedDelay, 0.5)
        XCTAssertTrue(native.appliedDelays.isEmpty)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.5)
        XCTAssertTrue(diagnostics.events.isEmpty)
    }

    func testDockHideToggleRestoresWithoutWritingAndKeepsOffAfterRestart() async {
        let suite = "DockHideToggleTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        let native = NativeDockServiceStub(states: [NativeDockAutohideState(enabled: true, delay: 0.7)])
        let coordinator = makeCoordinator(store: store, native: native)
        XCTAssertTrue(store.hidesNativeDock)

        let result = await coordinator.setNativeDockHidden(false)

        XCTAssertNil(result.error)
        XCTAssertEqual(native.events, ["restore"])
        XCTAssertFalse(store.hidesNativeDock)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.7)
        let restarted = AppSettingsStore(defaults: defaults)
        let next = NativeDockServiceStub()
        let startupError = await makeCoordinator(store: restarted, native: next).startNativeDockSession()
        XCTAssertNil(startupError)
        XCTAssertFalse(restarted.hidesNativeDock)
        XCTAssertEqual(next.events, ["restore"])
    }

    func testDockHideToggleRetainsOnWhenRestoreFailsAndAllowsRetry() async {
        let store = makeStore()
        let native = NativeDockServiceStub()
        native.restoreError = TestError.failed
        let coordinator = makeCoordinator(store: store, native: native)

        let failed = await coordinator.setNativeDockHidden(false)
        XCTAssertNotNil(failed.error)
        XCTAssertTrue(store.hidesNativeDock)

        native.restoreError = nil
        let retried = await coordinator.setNativeDockHidden(false)
        XCTAssertNil(retried.error)
        XCTAssertFalse(store.hidesNativeDock)

        let enabled = await coordinator.setNativeDockHidden(true)
        XCTAssertNil(enabled.error)
        XCTAssertTrue(store.hidesNativeDock)
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
    }

    func testDockHideToggleDoesNotOverwriteAnExplicitLegacyOffChoice() {
        let suite = "DockHideLegacyOffTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(AppSettingsStore.neverHideDelay, forKey: AppSettingsStore.requestedNativeDockDelayKey)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).hidesNativeDock)
    }

    func testNativeDockHidingDefaultsOnAndPersistsChoicesSeparatelyFromLegacyMirror() {
        let suite = "NativeDockRequestedDelayTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let requestedKey = "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.requestedDelay"
        defaults.set(999.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")

        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        XCTAssertNil(defaults.object(forKey: requestedKey))
        store.setNativeDockRequestedDelay(0.8)
        store.setNativeDockAutoHideDelay(0.3)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        store.setNativeDockRequestedDelay(nil)
        XCTAssertNil(AppSettingsStore(defaults: defaults).nativeDockRequestedDelay)
        defaults.set("invalid", forKey: requestedKey)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
    }

    func testNativeDockSessionHidesDockByDefaultWithoutReusingLegacyMirror() async {
        let native = NativeDockServiceStub()
        let store = makeStore(nativeDelay: AppSettingsStore.neverWakeDelay)
        let coordinator = makeCoordinator(store: store, native: native)

        let error = await coordinator.startNativeDockSession()

        XCTAssertNil(error)
        XCTAssertEqual(native.events, ["restore", "apply"])
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
        XCTAssertTrue(store.hidesNativeDock)
    }

    func testNativeDockSessionRecoversBeforeReapplyingExplicitChoice() async {
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: false, delay: nil),
            NativeDockAutohideState(enabled: true, delay: 0.8),
        ])
        let store = makeStore()
        store.setNativeDockRequestedDelay(0.8)
        let coordinator = makeCoordinator(store: store, native: native)

        let error = await coordinator.startNativeDockSession()

        XCTAssertNil(error)
        XCTAssertEqual(native.events, ["restore", "apply"])
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.8)
    }

    func testNativeDockStartupReloadsChoiceChangedByPreviousInstance() async {
        for previousInstanceChoice: Double? in [nil, 0.4] {
            let suite = "NativeDockPreviousInstanceTests.\(UUID().uuidString)"
            let previousDefaults = UserDefaults(suiteName: suite)!
            defer { previousDefaults.removePersistentDomain(forName: suite) }
            let previousStore = AppSettingsStore(defaults: previousDefaults)
            previousStore.setNativeDockRequestedDelay(0.8)
            let store = AppSettingsStore(defaults: UserDefaults(suiteName: suite)!)
            XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
            let native = NativeDockServiceStub()
            let coordinator = makeCoordinator(store: store, native: native)

            let error = await coordinator.startNativeDockSession {
                previousStore.setNativeDockRequestedDelay(previousInstanceChoice)
            }

            XCTAssertNil(error)
            XCTAssertEqual(
                store.nativeDockRequestedDelay,
                previousInstanceChoice.map { _ in AppSettingsStore.neverWakeDelay }
            )
            XCTAssertEqual(
                native.appliedDelays,
                previousInstanceChoice.map { _ in [AppSettingsStore.neverWakeDelay] } ?? []
            )
        }
    }

    func testPreviousVariantRecoveryRunsAfterTerminationAndPreservesExternalChanges() async {
        let previous = NativeDockServiceStub()
        previous.restoreFoundExternalChanges = true
        let current = NativeDockServiceStub()
        let store = makeStore()
        store.setNativeDockRequestedDelay(999)
        let coordinator = makeCoordinator(store: store, native: current)
        var terminated = false

        let error = await coordinator.startNativeDockSession(
            recovering: {
                XCTAssertTrue(terminated)
                XCTAssertTrue(current.events.isEmpty)
                return [previous]
            },
            after: {
                XCTAssertTrue(previous.events.isEmpty)
                terminated = true
            }
        )

        XCTAssertNil(error)
        XCTAssertEqual(previous.events, ["restore"])
        XCTAssertEqual(current.events, ["restore"])
        XCTAssertNil(store.nativeDockRequestedDelay)
    }

    func testPreviousVariantRecoveryFailureBlocksNewDockWrites() async {
        let previous = NativeDockServiceStub()
        previous.restoreError = TestError.failed
        let current = NativeDockServiceStub()
        let store = makeStore()
        store.setNativeDockRequestedDelay(999)
        let coordinator = makeCoordinator(store: store, native: current)

        let error = await coordinator.startNativeDockSession(recovering: { [previous] })
        let write = await coordinator.applyNativeDock(target: 0.4)
        let terminationError = await coordinator.finishNativeDockSession()

        XCTAssertNotNil(error)
        XCTAssertNotNil(write.error)
        XCTAssertNil(terminationError)
        XCTAssertEqual(previous.events, ["restore"])
        XCTAssertTrue(current.events.isEmpty)
    }

    func testNativeDockExternalChangesClearSavedChoiceAtStartupAndTermination() async {
        for restoresAtStartup in [true, false] {
            let native = NativeDockServiceStub()
            native.restoreFoundExternalChanges = true
            let store = makeStore()
            store.setNativeDockRequestedDelay(999.0)
            let coordinator = makeCoordinator(store: store, native: native)

            let error =
                if restoresAtStartup {
                    await coordinator.startNativeDockSession()
                } else {
                    await coordinator.finishNativeDockSession()
                }

            XCTAssertNil(error)
            XCTAssertNil(store.nativeDockRequestedDelay)
            XCTAssertTrue(native.appliedDelays.isEmpty)
        }
    }

    func testNativeDockMirrorAndFailedWritesPreserveRequestedChoice() async {
        let store = makeStore()
        store.setNativeDockRequestedDelay(0.8)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: true, delay: 0.3),
            NativeDockAutohideState(enabled: true, delay: 0.3),
            NativeDockAutohideState(enabled: true, delay: 0.3),
        ])
        let coordinator = makeCoordinator(store: store, native: native)
        _ = await coordinator.reconcileNativeDockMirror()
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.3)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)

        native.applyError = TestError.failed
        let outcome = await coordinator.applyNativeDock(target: 1.0)
        XCTAssertNotNil(outcome.error)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
    }

    func testNativeDockStartupFailureDoesNotReapplyOrRestoreOtherInstanceSettings() async {
        let diagnostics = observeDiagnostics()
        let native = NativeDockServiceStub()
        let store = makeStore()
        store.setNativeDockRequestedDelay(0.8)
        let coordinator = makeCoordinator(store: store, native: native)

        let startupError = await coordinator.startNativeDockSession { throw TestError.failed }
        let repeatedError = await coordinator.startNativeDockSession()
        let write = await coordinator.applyNativeDock(target: 0.4)
        let terminationError = await coordinator.finishNativeDockSession()

        XCTAssertNotNil(startupError)
        XCTAssertNotNil(repeatedError)
        XCTAssertNotNil(write.error)
        XCTAssertNil(terminationError)
        XCTAssertTrue(native.events.isEmpty)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        XCTAssertEqual(diagnostics.events, [.nativeDockSessionStartFailed])
    }

    func testNativeDockRestoreFailureSharesTheOriginalTask() async {
        let native = NativeDockServiceStub()
        native.restoreError = TestError.failed
        let coordinator = makeCoordinator(native: native)

        let first = await coordinator.finishNativeDockSession()
        let repeated = await coordinator.finishNativeDockSession()

        XCTAssertNotNil(first)
        XCTAssertNotNil(repeated)
        XCTAssertEqual(native.events, ["restore"])
    }

    func testPausedDockRefreshShowsRestoredAndExternalValuesWithoutAllowingWrites() async {
        let store = makeStore(nativeDelay: 0.8)
        store.setNativeDockRequestedDelay(0.8)
        store.setEnabled(false)
        let native = NativeDockServiceStub(states: [
            NativeDockAutohideState(enabled: false, delay: nil),
            NativeDockAutohideState(enabled: true, delay: 0.4),
        ])
        let coordinator = makeCoordinator(store: store, native: native)
        let finishError = await coordinator.finishNativeDockSession()
        XCTAssertNil(finishError)

        let restored = await coordinator.reconcileNativeDockMirror()
        XCTAssertTrue(restored)
        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.neverHideDelay)
        let external = await coordinator.reconcileNativeDockMirror()
        XCTAssertTrue(external)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.4)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)

        let write = await coordinator.applyNativeDock(target: 1.0)
        XCTAssertNotNil(write.error)
        XCTAssertTrue(native.appliedDelays.isEmpty)
    }

    func testNativeDockTerminationWaitsForSubmittedWriteAndRejectsLaterWrites() async {
        let reader = ControlledNativeDockStateReader()
        let native = ControlledNativeDockService(reader: reader)
        let coordinator = makeCoordinator(native: native)
        let write = Task { await coordinator.applyNativeDock(target: 0.8) }
        await reader.waitForReadCount(1)
        let finish = Task { await coordinator.finishNativeDockSession() }
        await Task.yield()
        await reader.resume(id: 0, state: NativeDockAutohideState(enabled: false, delay: nil))
        await reader.waitForReadCount(2)

        let rejected = await coordinator.applyNativeDock(target: 0.4)
        XCTAssertNotNil(rejected.error)
        XCTAssertEqual(native.restoreCount, 0)
        await reader.resume(id: 1, state: NativeDockAutohideState(enabled: true, delay: 0.8))
        let outcome = await write.value
        let finishError = await finish.value

        XCTAssertNil(outcome.error)
        XCTAssertNil(finishError)
        XCTAssertEqual(native.appliedDelays, [0.8])
        XCTAssertEqual(native.restoreCount, 1)
    }

    func testNativeDockStartupWaitsBeforeQueuedWrites() async {
        let gate = NativeDockStartupGate()
        let native = NativeDockServiceStub()
        let store = makeStore()
        store.setNativeDockRequestedDelay(0.8)
        let coordinator = makeCoordinator(store: store, native: native)
        let startup = Task { await coordinator.startNativeDockSession { await gate.wait() } }
        await gate.waitUntilStarted()
        let write = Task { await coordinator.applyNativeDock(target: 0.4) }
        await Task.yield()
        XCTAssertTrue(native.events.isEmpty)
        await gate.resume()
        let startupError = await startup.value
        let outcome = await write.value

        XCTAssertNil(startupError)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(native.events, ["restore", "apply", "apply"])
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay, 0.4])
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
    }

    func testNativeDockTerminationDuringStartupSkipsReapplication() async {
        let gate = NativeDockStartupGate()
        let native = NativeDockServiceStub()
        let store = makeStore()
        store.setNativeDockRequestedDelay(0.8)
        let coordinator = makeCoordinator(store: store, native: native)
        let startup = Task { await coordinator.startNativeDockSession { await gate.wait() } }
        await gate.waitUntilStarted()
        let finish = Task { await coordinator.finishNativeDockSession() }
        await Task.yield()
        await gate.resume()
        let startupError = await startup.value
        let finishError = await finish.value

        XCTAssertNil(startupError)
        XCTAssertNil(finishError)
        XCTAssertTrue(native.appliedDelays.isEmpty)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
    }

    func testPermissionGuideStartupRecoversDockWithoutHidingIt() async {
        let store = makeStore()
        store.setNativeDockRequestedDelay(AppSettingsStore.neverWakeDelay)
        let native = NativeDockServiceStub()
        let coordinator = makeCoordinator(store: store, native: native)
        let error = await coordinator.startNativeDockSession(reapplyRequestedDelay: false)
        XCTAssertNil(error)
        XCTAssertTrue(native.appliedDelays.isEmpty)
        XCTAssertEqual(native.events, ["restore"])
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
    }

    func testInitialPermissionGrantAppliesDeferredDockHidingOnlyOnce() async {
        for initiallyTrusted in [false, true] {
            let store = makeStore()
            let native = NativeDockServiceStub()
            let coordinator = makeCoordinator(store: store, native: native)
            let startup = await coordinator.startNativeDockSession(reapplyRequestedDelay: initiallyTrusted)
            XCTAssertNil(startup)
            XCTAssertEqual(native.appliedDelays.count, initiallyTrusted ? 1 : 0)

            let activation = await coordinator.activateNativeDockAfterPermissionGrant()
            let repeated = await coordinator.activateNativeDockAfterPermissionGrant()

            XCTAssertNil(activation)
            XCTAssertNil(repeated)
            XCTAssertEqual(native.events, ["restore", "apply"])
            XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
            XCTAssertTrue(store.hidesNativeDock)
        }
    }

    func testInitialPermissionGrantWaitsForPreviousInstanceRecovery() async {
        let gate = NativeDockStartupGate()
        let previous = NativeDockServiceStub()
        let native = NativeDockServiceStub()
        let coordinator = makeCoordinator(native: native)
        let startup = Task {
            await coordinator.startNativeDockSession(
                reapplyRequestedDelay: false,
                recovering: { [previous] },
                after: { await gate.wait() }
            )
        }
        await gate.waitUntilStarted()
        let activation = Task { await coordinator.activateNativeDockAfterPermissionGrant() }
        await Task.yield()
        XCTAssertTrue(previous.events.isEmpty)
        XCTAssertTrue(native.events.isEmpty)

        await gate.resume()
        let startupError = await startup.value
        let activationError = await activation.value

        XCTAssertNil(startupError)
        XCTAssertNil(activationError)
        XCTAssertEqual(previous.events, ["restore"])
        XCTAssertEqual(native.events, ["restore", "apply"])
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
    }

    func testInitialPermissionGrantKeepsDockOffChoicesAndExternalChanges() async {
        for externalChange in [false, true] {
            let gate = NativeDockStartupGate()
            let store = makeStore()
            let native = NativeDockServiceStub()
            native.restoreFoundExternalChanges = externalChange
            let coordinator = makeCoordinator(store: store, native: native)
            let startup = Task {
                await coordinator.startNativeDockSession(reapplyRequestedDelay: false, after: { await gate.wait() })
            }
            await gate.waitUntilStarted()
            let activation = Task { await coordinator.activateNativeDockAfterPermissionGrant() }
            if !externalChange { store.setNativeDockRequestedDelay(nil) }
            await gate.resume()
            let startupError = await startup.value
            let activationError = await activation.value

            XCTAssertNil(startupError)
            XCTAssertNil(activationError)
            XCTAssertEqual(native.events, ["restore"])
            XCTAssertTrue(native.appliedDelays.isEmpty)
            XCTAssertFalse(store.hidesNativeDock)
        }
    }

    func testInitialPermissionGrantCannotHideDockAfterDisableOrTermination() async {
        for terminating in [false, true] {
            let gate = NativeDockStartupGate()
            let store = makeStore()
            let native = NativeDockServiceStub()
            let coordinator = makeCoordinator(store: store, native: native)
            let startup = Task {
                await coordinator.startNativeDockSession(reapplyRequestedDelay: false, after: { await gate.wait() })
            }
            await gate.waitUntilStarted()
            let activation = Task { await coordinator.activateNativeDockAfterPermissionGrant() }
            let finish: Task<Error?, Never>?
            if terminating {
                finish = Task { await coordinator.finishNativeDockSession() }
            } else {
                store.setEnabled(false)
                finish = nil
            }
            await Task.yield()
            await gate.resume()
            let startupError = await startup.value
            let activationError = await activation.value
            let finishError = await finish?.value

            XCTAssertNil(startupError)
            XCTAssertNil(activationError)
            XCTAssertNil(finishError)
            XCTAssertTrue(native.appliedDelays.isEmpty)
            XCTAssertTrue(store.hidesNativeDock)
        }
    }

    func testInitialPermissionGrantDoesNotApplyAfterFailedRecovery() async {
        let native = NativeDockServiceStub()
        native.restoreError = TestError.failed
        let coordinator = makeCoordinator(native: native)
        let startup = await coordinator.startNativeDockSession(reapplyRequestedDelay: false)
        let activation = await coordinator.activateNativeDockAfterPermissionGrant()

        XCTAssertNotNil(startup)
        XCTAssertNotNil(activation)
        XCTAssertEqual(native.events, ["restore"])
        XCTAssertTrue(native.appliedDelays.isEmpty)
    }

    func testOverlappingDockWritesReadBackInSubmissionOrder() async {
        let reader = ControlledNativeDockStateReader()
        let native = ControlledNativeDockService(reader: reader)
        let store = makeStore()
        let coordinator = makeCoordinator(store: store, native: native)

        let first = Task { await coordinator.applyNativeDock(target: 0.2) }
        await reader.waitForReadCount(1)
        let second = Task { await coordinator.applyNativeDock(target: 0.8) }
        for (id, delay) in [1.0, 0.2, 0.2, 0.8].enumerated() {
            await reader.waitForReadCount(id + 1)
            await reader.resume(id: id, state: NativeDockAutohideState(enabled: true, delay: delay))
        }
        let firstResult = await first.value
        let secondResult = await second.value
        XCTAssertEqual(firstResult.resolvedDelay, 0.2)
        XCTAssertEqual(secondResult.resolvedDelay, 0.8)
        XCTAssertEqual(native.appliedDelays, [0.2, 0.8])
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.8)
    }

    func testOlderLaunchRefreshCannotOverwriteNewerResult() async {
        let reader = ControlledLaunchStateReader()
        let launch = ControlledLaunchService(reader: reader)
        let coordinator = SettingsCoordinator(
            store: makeStore(),
            drawerStore: makeDrawer(),
            launchAtLoginService: launch,
            nativeDockPreferencesService: NativeDockServiceStub(),
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered }
        )

        let older = Task { await coordinator.refreshLaunchAtLoginState() }
        await reader.waitForReadCount(1)
        let newer = Task { await coordinator.refreshLaunchAtLoginState() }
        await reader.waitForReadCount(2)

        await reader.resume(id: 1, state: .on)
        let newerAccepted = await newer.value
        XCTAssertTrue(newerAccepted)
        await reader.resume(id: 0, state: .off)
        let olderAccepted = await older.value
        XCTAssertFalse(olderAccepted)
        XCTAssertEqual(coordinator.launchAtLoginState, .on)
    }

    func testPrewarmReadCannotOverwriteNativeDockWrite() async {
        let reader = ControlledNativeDockStateReader()
        let native = ControlledNativeDockService(reader: reader)
        let store = makeStore(nativeDelay: 0.1)
        let coordinator = SettingsCoordinator(
            store: store,
            drawerStore: makeDrawer(),
            launchAtLoginService: LaunchServiceStub(state: .off),
            nativeDockPreferencesService: native,
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered }
        )

        let prewarm = Task { await coordinator.reconcileNativeDockMirror() }
        await reader.waitForReadCount(1)
        let write = Task { await coordinator.applyNativeDock(target: 0.9) }
        await reader.waitForReadCount(2)

        await reader.resume(id: 0, state: NativeDockAutohideState(enabled: true, delay: 0.2))
        let prewarmAccepted = await prewarm.value
        XCTAssertFalse(prewarmAccepted)
        await reader.resume(id: 1, state: NativeDockAutohideState(enabled: true, delay: 0.3))
        await reader.waitForReadCount(3)
        await reader.resume(id: 2, state: NativeDockAutohideState(enabled: true, delay: 0.9))

        let outcome = await write.value
        XCTAssertEqual(native.appliedDelays, [0.9])
        XCTAssertEqual(outcome.resolvedDelay, 0.9)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.9)
    }

    /// 메뉴와 설정 창의 업데이트 확인이 주입한 같은 업데이트 객체로 전달되는지 검증.
    func testUpdateCheckGoesThroughTheSingleSharedUpdater() {
        let updates = UpdateControlStub()
        let coordinator = makeCoordinator(updates: updates)

        XCTAssertTrue(coordinator.canCheckForUpdates)
        XCTAssertTrue(coordinator.isUpdaterAvailable)
        coordinator.checkForUpdates()
        coordinator.checkForUpdates()
        XCTAssertEqual(updates.checkCount, 2)

        updates.canCheckForUpdates = false
        XCTAssertFalse(coordinator.canCheckForUpdates)
        coordinator.checkForUpdates()
        XCTAssertEqual(updates.checkCount, 2)
        updates.isUpdaterAvailable = false
        XCTAssertFalse(coordinator.isUpdaterAvailable)
    }

    func testAutomaticUpdateTogglePassesStraightThroughToTheUpdater() {
        let updates = UpdateControlStub()
        let coordinator = makeCoordinator(updates: updates)

        coordinator.automaticallyChecksForUpdates = false
        XCTAssertFalse(updates.automaticallyChecksForUpdates)
        XCTAssertFalse(coordinator.automaticallyChecksForUpdates)

        updates.automaticallyChecksForUpdates = true
        XCTAssertTrue(coordinator.automaticallyChecksForUpdates)
    }

    func testBetaUpdateTogglePassesChoiceAndAnnouncesItToTheSettingsWindow() {
        let updates = UpdateControlStub()
        let coordinator = makeCoordinator(updates: updates)
        var announcements = 0
        let subscription = coordinator.objectWillChange.sink { announcements += 1 }
        defer { subscription.cancel() }

        XCTAssertFalse(coordinator.receivesBetaUpdates)
        coordinator.receivesBetaUpdates = true
        XCTAssertTrue(updates.receivesBetaUpdates)
        XCTAssertTrue(coordinator.receivesBetaUpdates)
        XCTAssertEqual(announcements, 1)

        updates.receivesBetaUpdates = false
        XCTAssertFalse(coordinator.receivesBetaUpdates)
    }

    /// 업데이터에 전달한 토글 변경도 설정 창에 알림. 실제 값과 체크박스 표시의 불일치 방지.
    func testAutomaticUpdateToggleAnnouncesTheChangeToTheSettingsWindow() {
        let coordinator = makeCoordinator(updates: UpdateControlStub())
        var announcements = 0
        let subscription = coordinator.objectWillChange.sink { announcements += 1 }
        defer { subscription.cancel() }

        coordinator.automaticallyChecksForUpdates = false

        XCTAssertEqual(announcements, 1)
    }

    func testApplyShortcutRejectionNeverReachesRegistrar() {
        let store = makeStore()
        var registrarCalls = 0
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { _ in
                registrarCalls += 1
                return .registered
            }
        )

        let result = coordinator.applyEdgeToggleShortcut(
            StoredHotKeyShortcut(keyCode: 0, carbonModifiers: 0, glyphs: "A")
        )

        guard case .failure(let error) = result else { return XCTFail("⌘, ⌃, ⌥가 모두 없는 조합은 거부해야 합니다.") }
        XCTAssertEqual(error, .rejected(.missingPrimaryModifier))
        XCTAssertEqual(registrarCalls, 0, "유효성 검사에서 거부된 단축키는 등록을 시도하지 않아야 합니다.")
        XCTAssertNil(store.edgeToggleShortcut)
    }

    func testApplyShortcutRegistrationFailureLeavesStoreUnchanged() {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store, hotKeys: { _ in .registrationFailed(-9878) })

        let result = coordinator.applyEdgeToggleShortcut(
            StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        )

        guard case .failure(let error) = result else { return XCTFail("단축키 등록 오류를 반환해야 합니다.") }
        XCTAssertEqual(error, .registrationFailed)
        XCTAssertNil(store.edgeToggleShortcut, "등록에 실패한 단축키는 저장하지 않아야 합니다.")
    }

    func testApplyShortcutSuccessPersistsAndResetRemoves() {
        let store = makeStore()
        var registered: [GlobalHotKeyShortcut] = []
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { shortcut in
                registered.append(shortcut)
                return .registered
            }
        )

        let custom = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        if case .failure = coordinator.applyEdgeToggleShortcut(custom) { XCTFail("허용된 키 조합은 등록해야 합니다.") }
        XCTAssertEqual(store.edgeToggleShortcut, custom)
        XCTAssertEqual(registered.last?.keyCode, 40)
        XCTAssertEqual(
            registered.last?.signature,
            GlobalHotKeyShortcut.edgeAutoHideMode.signature,
            "키 조합을 바꿔도 단축키의 등록 식별자는 유지해야 합니다."
        )

        if case .failure = coordinator.applyEdgeToggleShortcut(nil) { XCTFail("기본 단축키를 복원해야 합니다.") }
        XCTAssertNil(store.edgeToggleShortcut)
        XCTAssertEqual(registered.last, .edgeAutoHideMode)
    }

    func testStartMenuShortcutAddsChangesAndRemovesWithoutRegisteringADefault() throws {
        let store = makeStore()
        var registered: [GlobalHotKeyShortcut?] = []
        let coordinator = makeCoordinator(
            store: store,
            startMenuHotKeys: {
                registered.append($0)
                return .registered
            }
        )
        XCTAssertTrue(registered.isEmpty)
        let first = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        let second = StoredHotKeyShortcut(keyCode: 37, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘L")

        try coordinator.applyStartMenuShortcut(first).get()
        try coordinator.applyStartMenuShortcut(second).get()
        XCTAssertEqual(store.startMenuShortcut, second)
        try coordinator.applyStartMenuShortcut(nil).get()

        XCTAssertNil(store.startMenuShortcut)
        XCTAssertEqual(
            registered,
            [GlobalHotKeyShortcut(startMenu: first), GlobalHotKeyShortcut(startMenu: second), nil]
        )
        XCTAssertNil(store.edgeToggleShortcut)
    }

    func testStartMenuShortcutRejectsInvalidInputAndKeepsPreviousOnRegistrationFailure() {
        let store = makeStore()
        let previous = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        store.setStartMenuShortcut(previous)
        var calls = 0
        let coordinator = makeCoordinator(
            store: store,
            startMenuHotKeys: { _ in
                calls += 1
                return .registrationFailed(-9878)
            }
        )
        XCTAssertThrowsError(
            try coordinator.applyStartMenuShortcut(StoredHotKeyShortcut(keyCode: 0, carbonModifiers: 0, glyphs: "A"))
                .get()
        ) { XCTAssertEqual($0 as? HotKeyChangeError, .rejected(.missingPrimaryModifier)) }
        XCTAssertEqual(calls, 0)
        let next = StoredHotKeyShortcut(keyCode: 37, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘L")
        XCTAssertThrowsError(try coordinator.applyStartMenuShortcut(next).get()) {
            XCTAssertEqual($0 as? HotKeyChangeError, .registrationFailed)
        }
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(store.startMenuShortcut, previous)
    }

    func testStartMenuAndAutoHideShortcutsRejectEachOthersCombinationsBeforeRegistration() throws {
        let store = makeStore()
        var edgeCalls = 0
        var startCalls = 0
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { _ in
                edgeCalls += 1
                return .registered
            },
            startMenuHotKeys: { _ in
                startCalls += 1
                return .registered
            }
        )
        let edgeDefault = GlobalHotKeyShortcut.edgeAutoHideMode
        let sameDefault = StoredHotKeyShortcut(
            keyCode: edgeDefault.keyCode,
            carbonModifiers: edgeDefault.carbonModifiers,
            glyphs: "different display text"
        )
        XCTAssertThrowsError(try coordinator.applyStartMenuShortcut(sameDefault).get()) {
            XCTAssertEqual($0 as? HotKeyChangeError, .conflictsWithTaskbarAction)
        }
        XCTAssertEqual(startCalls, 0)

        let custom = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        try coordinator.applyStartMenuShortcut(custom).get()
        XCTAssertThrowsError(try coordinator.applyEdgeToggleShortcut(custom).get()) {
            XCTAssertEqual($0 as? HotKeyChangeError, .conflictsWithTaskbarAction)
        }
        XCTAssertEqual(edgeCalls, 0)
        try coordinator.applyStartMenuShortcut(nil).get()
        try coordinator.applyEdgeToggleShortcut(custom).get()
        XCTAssertThrowsError(try coordinator.applyStartMenuShortcut(custom).get()) {
            XCTAssertEqual($0 as? HotKeyChangeError, .conflictsWithTaskbarAction)
        }
        XCTAssertEqual(startCalls, 2)

        try coordinator.applyStartMenuShortcut(sameDefault).get()
        XCTAssertThrowsError(try coordinator.applyEdgeToggleShortcut(nil).get()) {
            XCTAssertEqual($0 as? HotKeyChangeError, .conflictsWithTaskbarAction)
        }
        XCTAssertEqual(edgeCalls, 1)
    }

    func testPauseCoalescesInputAndKeepsFailureDisabled() async {
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        var completion: CheckedContinuation<Void, Never>?
        var calls: [Bool] = []
        coordinator.activationHandler = { enabled in
            calls.append(enabled)
            await withCheckedContinuation { completion = $0 }
        }
        coordinator.setEnabled(false)
        XCTAssertFalse(store.isEnabled)
        XCTAssertTrue(coordinator.isChangingActivation)
        XCTAssertThrowsError(try coordinator.applyTheme(.windows10).get())
        XCTAssertThrowsError(try coordinator.applyEdgeToggleShortcut(nil).get())
        XCTAssertThrowsError(try coordinator.applyStartMenuShortcut(nil).get())
        coordinator.setEnabled(true)
        while completion == nil { await Task.yield() }
        XCTAssertEqual(calls, [false])
        completion?.resume()
        await coordinator.waitForActivationChange()
        XCTAssertFalse(coordinator.isChangingActivation)
        coordinator.activationHandler = { _ in throw CancellationError() }
        var failure = false
        coordinator.setEnabled(true) { _ in failure = true }
        await coordinator.waitForActivationChange()
        XCTAssertTrue(failure)
        XCTAssertFalse(store.isEnabled)
    }

    func testPausedSettingsDoNotRegisterGlobalShortcutsAndResetOnlyPresetValues() {
        let suite = "PausedSettingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        store.setEnabled(false)
        store.setShowMenuBarIcon(false)
        store.setStartIcon("png", png: Data([1, 2, 3]))
        var options = StartMenuPreferences()
        options.listFraction = 0.62
        options.showsPins = false
        store.setStartMenuPreferences(options)
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { _ in
                XCTFail("Paused registration")
                return .monitorUnavailable
            },
            startMenuHotKeys: { _ in
                XCTFail("Paused registration")
                return .monitorUnavailable
            }
        )
        let shortcut = StoredHotKeyShortcut(
            keyCode: UInt32(kVK_ANSI_A),
            carbonModifiers: UInt32(cmdKey | shiftKey),
            glyphs: "⇧⌘A"
        )
        XCTAssertNoThrow(try coordinator.applyStartMenuShortcut(shortcut).get())
        XCTAssertNoThrow(try coordinator.applyEdgeToggleShortcut(nil).get())
        XCTAssertNoThrow(try coordinator.applyTheme(.windows10).get())
        XCTAssertEqual(store.startMenuPreferences, StartMenuPreferences())
        XCTAssertEqual(store.startIcon, "win10")
        XCTAssertFalse(store.isThemeCustomized)
        XCTAssertFalse(store.isEnabled)
        XCTAssertTrue(store.showMenuBarIcon)
        XCTAssertEqual(store.startIconPNG, Data([1, 2, 3]))
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.isEnabled)
        XCTAssertTrue(reloaded.showMenuBarIcon)
        XCTAssertEqual(reloaded.startMenuPreferences, StartMenuPreferences())
    }

    func testDockSessionCanResumeAfterPauseAndRestoreAgain() async {
        let store = makeStore()
        let native = NativeDockServiceStub()
        let coordinator = makeCoordinator(store: store, native: native)
        let startError = await coordinator.startNativeDockSession()
        XCTAssertNil(startError)
        let finishError0 = await coordinator.finishNativeDockSession()
        XCTAssertNil(finishError0)
        let resumeError = await coordinator.resumeNativeDockSession()
        XCTAssertNil(resumeError)
        let outcome = await coordinator.applyNativeDock(target: 0.8)
        XCTAssertNil(outcome.error)
        XCTAssertEqual(native.appliedRecommendations.last?.autoHideDelay, 0.8)
        let finishError1 = await coordinator.finishNativeDockSession()
        XCTAssertNil(finishError1)
    }

    func testColdPausedLaunchRejectsWelcomeDockChangesWithoutWriting() async {
        let store = makeStore()
        store.setEnabled(false)
        store.setNativeDockRequestedDelay(0.8)
        let native = NativeDockServiceStub()
        let coordinator = makeCoordinator(store: store, native: native)
        let startupError = await coordinator.startNativeDockSession(reapplyRequestedDelay: false)
        XCTAssertNil(startupError)

        let outcome = await coordinator.applyNativeDock(
            recommendations: WelcomeGuideSelection.recommended.recommendations(
                hideDelay: AppSettingsStore.neverWakeDelay
            )
        )
        XCTAssertNotNil(outcome.error)
        XCTAssertTrue(native.appliedRecommendations.isEmpty)
        XCTAssertEqual(native.events, ["restore"])
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        XCTAssertFalse(store.isEnabled)
    }

    func testFailedDockResumeRestoresPartialChangesAndLeavesWritesBlocked() async {
        let store = makeStore()
        store.setNativeDockRequestedDelay(0.8)
        let native = NativeDockServiceStub()
        let coordinator = makeCoordinator(store: store, native: native)
        let pauseError = await coordinator.finishNativeDockSession()
        XCTAssertNil(pauseError)
        native.applyError = TestError.failed

        let resumeError = await coordinator.resumeNativeDockSession()
        XCTAssertNotNil(resumeError)
        XCTAssertEqual(native.events, ["restore", "restore", "apply", "restore"])
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
        let write = await coordinator.applyNativeDock(target: 0.4)
        XCTAssertNotNil(write.error)
        XCTAssertEqual(native.appliedDelays, [AppSettingsStore.neverWakeDelay])
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
    }

    func testMinimizeControlsCanExplicitlyRestoreGenieAndSeparateDockIcons() {
        var preferences = NativeDockRecommendations(
            autoHideDelay: nil,
            minimizeEffectScale: true,
            minimizeIntoAppIcon: true
        )
        preferences.minimizeEffect = .genie
        preferences.minimizeIntoApplication = false
        XCTAssertEqual(
            NativeDockPreferencesService.commands(for: preferences).map(\.arguments),
            [
                ["write", "com.apple.dock", "mineffect", "-string", "genie"],
                ["write", "com.apple.dock", "minimize-to-application", "-bool", "false"],
                ["Dock"],
            ]
        )
        preferences.minimizeEffectScale = false
        preferences.minimizeIntoAppIcon = false
        XCTAssertFalse(preferences.isEmpty)
    }

    func testMinimizeSettingRefreshesActualResultAfterSuccessAndFailure() async {
        let store = makeStore(nativeDelay: 0.3)
        let native = NativeDockServiceStub(states: [NativeDockAutohideState(enabled: true, delay: 0.9)])
        let coordinator = makeCoordinator(store: store, native: native)
        native.minimizePreferences = DockMinimizePreferences(effect: .scale, intoApplication: true)
        await coordinator.refreshDockMinimizePreferences()
        XCTAssertEqual(coordinator.dockMinimizePreferences, native.minimizePreferences)

        native.minimizePreferences = DockMinimizePreferences(effect: .genie, intoApplication: true)
        let success = await coordinator.applyDockMinimize(effect: .genie)
        XCTAssertNil(success)
        XCTAssertEqual(native.appliedRecommendations.last?.minimizeEffect, .genie)
        XCTAssertNil(native.appliedRecommendations.last?.minimizeIntoApplication)
        XCTAssertEqual(coordinator.dockMinimizePreferences, native.minimizePreferences)

        native.applyError = TestError.failed
        let failure = await coordinator.applyDockMinimize(intoApplication: false)
        XCTAssertNotNil(failure)
        XCTAssertEqual(native.appliedRecommendations.last?.minimizeIntoApplication, false)
        XCTAssertEqual(coordinator.dockMinimizePreferences?.intoApplication, true)
        XCTAssertTrue(native.appliedDelays.isEmpty)
        XCTAssertEqual(native.states.count, 1)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 0.3)

        native.minimizePreferences = nil
        await coordinator.refreshDockMinimizePreferences()
        XCTAssertNil(coordinator.dockMinimizePreferences)
    }

    func testPausedMinimizeSettingRejectsWritesAndStillRefreshesActualState() async {
        let store = makeStore()
        store.setEnabled(false)
        let native = NativeDockServiceStub()
        native.minimizePreferences = DockMinimizePreferences(effect: .scale, intoApplication: true)
        let coordinator = makeCoordinator(store: store, native: native)

        let error = await coordinator.applyDockMinimize(effect: .genie, intoApplication: false)

        XCTAssertNotNil(error)
        XCTAssertTrue(native.appliedRecommendations.isEmpty)
        XCTAssertEqual(coordinator.dockMinimizePreferences, native.minimizePreferences)
    }

    func testConfigurationImportRollsBackShortcutRegistrationBeforeAnySettingWrite() throws {
        let source = makeStore()
        source.applyThemeDefaults(.windows10)
        source.setStartMenuShortcut(
            StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(controlKey | cmdKey), glyphs: "⌃⌘K")
        )
        let config = TaskbarConfiguration(store: source, startPins: [], taskbarPins: [])
        let store = makeStore()
        store.applyThemeDefaults(.recommended)
        store.setTaskbarTransparency(77)
        let before = TaskbarThemePreferences(store: store)
        var edgeCalls: [GlobalHotKeyShortcut] = []
        var startCalls: [GlobalHotKeyShortcut?] = []
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { key in
                edgeCalls.append(key)
                return .registered
            },
            startMenuHotKeys: { key in
                startCalls.append(key)
                return key == nil ? .registered : .registrationFailed(-9878)
            }
        )
        XCTAssertThrowsError(try coordinator.importConfiguration(config))
        XCTAssertEqual(TaskbarThemePreferences(store: store), before)
        XCTAssertNil(store.startMenuShortcut)
        XCTAssertEqual(edgeCalls.count, 2)
        XCTAssertEqual(startCalls.count, 3)
        XCTAssertNil(startCalls.last!)
    }

    func testConfigurationImportNormalizesPNGBeforeWriting() throws {
        let source = makeStore()
        source.applyThemeDefaults(.windows10)
        let image = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: 512,
                pixelsHigh: 1024,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        source.setStartIcon("png", png: try XCTUnwrap(image.representation(using: .png, properties: [:])))
        let config = TaskbarConfiguration(store: source, startPins: [], taskbarPins: [])
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        try coordinator.importConfiguration(config)
        let imported = try XCTUnwrap(NSBitmapImageRep(data: XCTUnwrap(store.startIconPNG)))
        XCTAssertEqual(imported.pixelsWide, 128)
        XCTAssertEqual(imported.pixelsHigh, 256)
        XCTAssertEqual(store.startIcon, "png")

        // 잘못된 PNG는 테마·아이콘을 포함한 설정 전체를 유지.
        source.applyThemeDefaults(.windows11)
        source.setStartIcon("png", png: Data("invalid png".utf8))
        let before = coordinator.configuration()
        XCTAssertThrowsError(
            try coordinator.importConfiguration(
                TaskbarConfiguration(store: source, startPins: [], taskbarPins: [])
            )
        )
        XCTAssertEqual(coordinator.configuration(), before)
    }

    func testConfigurationImportCanSwapShortcutsAndPausedImportDoesNotRegister() throws {
        let source = makeStore()
        source.applyThemeDefaults(.windows10)
        let custom = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(controlKey | cmdKey), glyphs: "⌃⌘K")
        let standard = GlobalHotKeyShortcut.edgeAutoHideMode
        source.setEdgeToggleShortcut(custom)
        source.setStartMenuShortcut(
            StoredHotKeyShortcut(
                keyCode: standard.keyCode,
                carbonModifiers: standard.carbonModifiers,
                glyphs: standard.displayGlyphs
            )
        )
        let config = TaskbarConfiguration(store: source, startPins: ["com.apple.Music"], taskbarPins: [])
        let store = makeStore()
        store.setStartMenuShortcut(custom)
        var registeredEdge = standard
        var registeredStart: GlobalHotKeyShortcut? = GlobalHotKeyShortcut(startMenu: custom)
        var calls = 0
        let coordinator = makeCoordinator(
            store: store,
            hotKeys: { key in
                calls += 1
                guard key.keyCode != registeredStart?.keyCode else { return .registrationFailed(-9878) }
                registeredEdge = key
                return .registered
            },
            startMenuHotKeys: { key in
                calls += 1
                guard key?.keyCode != registeredEdge.keyCode else { return .registrationFailed(-9878) }
                registeredStart = key
                return .registered
            }
        )
        try coordinator.importConfiguration(config)
        XCTAssertEqual(store.edgeToggleShortcut, custom)
        XCTAssertEqual(store.startMenuShortcut?.keyCode, standard.keyCode)
        XCTAssertEqual(coordinator.configuration().pinnedStartApps, ["com.apple.Music"])
        XCTAssertEqual(TaskbarThemePreferences(store: store), config.preferences)
        store.setEnabled(false)
        let previousCalls = calls
        try coordinator.importConfiguration(config)
        XCTAssertEqual(calls, previousCalls)
        XCTAssertFalse(store.isEnabled)
    }

    func testNativeMenusExposeOnlyTheirOwnCommandsAndKeepVisibilityNotifications() {
        _ = NSApplication.shared
        let store = makeStore()
        store.setShowMenuBarIcon(false)
        let coordinator = makeCoordinator(store: store)
        var visibility: [Bool] = []
        var quitCount = 0
        var settingsCount = 0
        let taskbarSettingsOpened = expectation(description: "작업표시줄 메뉴에서 설정 열기")
        let statusSettingsOpened = expectation(description: "메뉴 막대에서 설정 열기")
        let controller = StatusMenuController(
            store: store,
            settingsCoordinator: coordinator,
            onShowSettings: {
                settingsCount += 1
                if settingsCount == 1 { taskbarSettingsOpened.fulfill() }
                if settingsCount == 2 { statusSettingsOpened.fulfill() }
            },
            onMenuVisibilityChanged: { visibility.append($0) },
            onQuit: { quitCount += 1 }
        )
        defer { NSStatusBar.system.removeStatusItem(controller.statusItem) }
        XCTAssertEqual(
            controller.menu.items.filter { !$0.isSeparatorItem }.map(\.title),
            [String(localized: "Settings"), String(localized: "Quit")]
        )
        XCTAssertFalse(controller.menu.items.contains(where: \.isSeparatorItem))
        XCTAssertEqual(
            controller.taskbarMenu.items.map(\.title),
            [String(localized: "Menu Settings"), String(localized: "System Settings"), String(localized: "Quit")]
        )
        XCTAssertTrue((controller.menu.items + controller.taskbarMenu.items).allSatisfy { $0.keyEquivalent.isEmpty })
        controller.menuWillOpen(controller.taskbarMenu)
        controller.menuDidClose(controller.taskbarMenu)
        XCTAssertEqual(visibility, [true, false])
        controller.taskbarMenu.performActionForItem(at: 0)
        wait(for: [taskbarSettingsOpened], timeout: 1)
        XCTAssertEqual(settingsCount, 1)
        controller.taskbarMenu.performActionForItem(at: 2)
        XCTAssertEqual(quitCount, 1)
        controller.menu.performActionForItem(at: 0)
        wait(for: [statusSettingsOpened], timeout: 1)
        XCTAssertEqual(settingsCount, 2)
        controller.menu.performActionForItem(at: 1)
        XCTAssertEqual(quitCount, 2)
    }

    func testMenuBarVisibilityRemainsIndependentOfActivation() {
        _ = NSApplication.shared
        let store = makeStore()
        let coordinator = makeCoordinator(store: store)
        let controller = StatusMenuController(
            store: store,
            settingsCoordinator: coordinator,
            onShowSettings: {},
            onQuit: {}
        )
        defer { NSStatusBar.system.removeStatusItem(controller.statusItem) }

        for visible in [false, true, false] {
            let wasEnabled = store.isEnabled
            store.setShowMenuBarIcon(visible)
            XCTAssertEqual(store.isEnabled, wasEnabled)
            for enabled in [true, false, true] {
                store.setEnabled(enabled)
                // 실제 Combine 구독으로 반영된 NSStatusItem 상태 확인.
                RunLoop.main.run(until: Date().addingTimeInterval(0.01))
                XCTAssertEqual(controller.statusItem.isVisible, visible)
                XCTAssertEqual(store.showMenuBarIcon, visible)
            }
        }
    }

    private func makeCoordinator(
        store: AppSettingsStore? = nil,
        drawer: DrawerStore? = nil,
        recent: RecentAppStore? = nil,
        launch: LaunchServiceStub? = nil,
        native: NativeDockPreferencesServicing? = nil,
        updates: UpdateControlStub? = nil,
        hotKeys: ((GlobalHotKeyShortcut) -> GlobalHotKeyMonitor.RegistrationStatus)? = nil,
        startMenuHotKeys: ((GlobalHotKeyShortcut?) -> GlobalHotKeyMonitor.RegistrationStatus)? = nil
    ) -> SettingsCoordinator {
        SettingsCoordinator(
            store: store ?? makeStore(),
            drawerStore: drawer ?? makeDrawer(),
            recentAppStore: recent,
            launchAtLoginService: launch ?? LaunchServiceStub(state: .off),
            nativeDockPreferencesService: native ?? NativeDockServiceStub(),
            updateService: updates ?? UpdateControlStub(),
            hotKeyRegistrar: hotKeys ?? { _ in .registered },
            startMenuHotKeyRegistrar: startMenuHotKeys ?? { _ in .registered }
        )
    }

    private func makeDrawer() -> DrawerStore {
        let suite = "SettingsCoordinatorDrawerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return DrawerStore(defaults: defaults, readDockTiles: { nil })
    }

    private func makeStore(
        launchAtLogin: Bool = false,
        nativeDelay: Double = AppSettingsStore.defaultNativeDockAutoHideDelay
    ) -> AppSettingsStore {
        let suite = "SettingsCoordinatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(launchAtLogin, forKey: "io.github.kimchanhyung98.taskbar.launchAtLogin")
        defaults.set(nativeDelay, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")
        return AppSettingsStore(defaults: defaults)
    }
    func testNativeDockRestoreFailureIsRecordedOnlyForTheOriginalTask() async {
        let diagnostics = observeDiagnostics()
        let native = NativeDockServiceStub()
        native.restoreError = TestError.failed
        let coordinator = makeCoordinator(native: native)

        let first = await coordinator.finishNativeDockSession()
        let repeated = await coordinator.finishNativeDockSession()

        XCTAssertNotNil(first)
        XCTAssertNotNil(repeated)
        XCTAssertEqual(native.events, ["restore"])
        XCTAssertEqual(diagnostics.events, [.nativeDockRestoreFailed])
    }

    func testCancelledSettingOperationsDoNotRecordFailures() async {
        let diagnostics = observeDiagnostics()
        let launch = LaunchServiceStub(state: .off)
        launch.setError = CancellationError()
        let native = NativeDockServiceStub()
        native.applyError = CancellationError()
        native.restoreError = CancellationError()
        let coordinator = makeCoordinator(launch: launch, native: native)

        guard case .failure(let loginError) = coordinator.setLaunchAtLogin(true) else {
            return XCTFail("expected cancellation")
        }
        let write = await coordinator.applyNativeDock(target: 0.4)
        let restore = await coordinator.finishNativeDockSession()
        let startup = await makeCoordinator().startNativeDockSession { throw CancellationError() }

        XCTAssertTrue(loginError is CancellationError)
        XCTAssertTrue(write.error is CancellationError)
        XCTAssertTrue(restore is CancellationError)
        XCTAssertTrue(startup is CancellationError)
        XCTAssertTrue(diagnostics.events.isEmpty)
    }

    private func observeDiagnostics() -> SettingsDiagnosticsSpy {
        let spy = SettingsDiagnosticsSpy()
        let observer = TaskbarDiagnostics.observe { event, _ in spy.record(event) }
        addTeardownBlock { TaskbarDiagnostics.removeObserver(observer) }
        return spy
    }

}

@MainActor
private final class LaunchServiceStub: LaunchAtLoginServicing {
    var state: LaunchAtLoginState
    var stateAfterSet: LaunchAtLoginState?
    var setError: Error?

    init(state: LaunchAtLoginState) {
        self.state = state
    }

    func currentState() async -> LaunchAtLoginState { state }

    func setEnabled(_ enabled: Bool) throws {
        if let setError { throw setError }
        state = stateAfterSet ?? (enabled ? .on : .off)
    }

    func openSystemSettings() {}
}

@MainActor
private final class NativeDockServiceStub: NativeDockPreferencesServicing {
    let isAvailable: Bool
    var states: [NativeDockAutohideState?]
    var applyError: Error?
    var restoreError: Error?
    var appliedDelays: [Double] = []
    var appliedRecommendations: [NativeDockRecommendations] = []
    var events: [String] = []
    var restoreFoundExternalChanges = false
    var minimizePreferences: DockMinimizePreferences?

    init(isAvailable: Bool = true, states: [NativeDockAutohideState?] = []) {
        self.isAvailable = isAvailable
        self.states = states
    }

    func apply(recommendations: NativeDockRecommendations) throws {
        events.append("apply")
        appliedRecommendations.append(recommendations)
        if let delay = recommendations.autoHideDelay { appliedDelays.append(delay) }
        if let applyError { throw applyError }
    }

    func currentAutohideState() async -> NativeDockAutohideState? {
        states.isEmpty ? nil : states.removeFirst()
    }

    func currentMinimizePreferences() async -> DockMinimizePreferences? { minimizePreferences }

    func openSystemSettings() -> Bool { true }

    func restoreAutohidePreferences() throws -> Bool {
        events.append("restore")
        if let restoreError { throw restoreError }
        return restoreFoundExternalChanges
    }
}

/// 시작 작업을 명시적으로 멈춰 후속 쓰기·종료 요청의 순서 검증.
private actor NativeDockStartupGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var started = false

    func wait() async {
        await withCheckedContinuation {
            continuation = $0
            started = true
        }
    }

    func waitUntilStarted() async {
        while !started { await Task.yield() }
    }

    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

/// 읽기 요청별 완료 순서를 제어해 늦게 끝난 이전 결과의 덮어쓰기 재현.
private actor ControlledLaunchStateReader {
    private var nextID = 0
    private var continuations: [Int: CheckedContinuation<LaunchAtLoginState, Never>] = [:]

    func read() async -> LaunchAtLoginState {
        let id = nextID
        nextID += 1
        return await withCheckedContinuation { continuations[id] = $0 }
    }

    func waitForReadCount(_ count: Int) async {
        while nextID < count { await Task.yield() }
    }

    func resume(id: Int, state: LaunchAtLoginState) {
        continuations.removeValue(forKey: id)?.resume(returning: state)
    }
}

@MainActor
private final class ControlledLaunchService: LaunchAtLoginServicing {
    private let reader: ControlledLaunchStateReader

    init(reader: ControlledLaunchStateReader) {
        self.reader = reader
    }

    func currentState() async -> LaunchAtLoginState { await reader.read() }
    func setEnabled(_ enabled: Bool) throws {}
    func openSystemSettings() {}
}

/// Dock 읽기를 요청 번호별로 완료해 읽기·쓰기 경쟁 순서를 제어.
private actor ControlledNativeDockStateReader {
    private var nextID = 0
    private var continuations: [Int: CheckedContinuation<NativeDockAutohideState?, Never>] = [:]

    func read() async -> NativeDockAutohideState? {
        let id = nextID
        nextID += 1
        return await withCheckedContinuation { continuations[id] = $0 }
    }

    func waitForReadCount(_ count: Int) async {
        while nextID < count { await Task.yield() }
    }

    func resume(id: Int, state: NativeDockAutohideState?) {
        continuations.removeValue(forKey: id)?.resume(returning: state)
    }
}

@MainActor
private final class ControlledNativeDockService: NativeDockPreferencesServicing {
    let isAvailable = true
    private let reader: ControlledNativeDockStateReader
    private(set) var appliedDelays: [Double] = []
    private(set) var appliedRecommendations: [NativeDockRecommendations] = []
    private(set) var restoreCount = 0

    init(reader: ControlledNativeDockStateReader) {
        self.reader = reader
    }

    func apply(recommendations: NativeDockRecommendations) throws {
        appliedRecommendations.append(recommendations)
        if let delay = recommendations.autoHideDelay { appliedDelays.append(delay) }
    }
    func currentAutohideState() async -> NativeDockAutohideState? { await reader.read() }
    func openSystemSettings() -> Bool { true }
    func restoreAutohidePreferences() throws -> Bool {
        restoreCount += 1
        return false
    }
}

@MainActor
private final class UpdateControlStub: UpdateControlling {
    var isUpdaterAvailable = true
    var canCheckForUpdates = true
    var pendingUpdateVersion: String?
    var isPendingUpdateReadyToInstall = false
    var automaticallyChecksForUpdates = true
    var automaticallyDownloadsUpdates = true
    var receivesBetaUpdates = false
    private(set) var checkCount = 0

    private let subject = PassthroughSubject<Void, Never>()
    var changes: AnyPublisher<Void, Never> { subject.eraseToAnyPublisher() }

    func checkForUpdates() { checkCount += 1 }
}

private enum TestError: Error {
    case failed
}

@MainActor
final class NativeDockRestoreTests: XCTestCase {
    func testVariantHandoffRecoversOriginalDockBeforeRecordingNewBaseline() async throws {
        for scenario in ["initial", "restart", "resume"] {
            let original: [String: Any] = ["orientation": "left", "tilesize": 52, "autohide-delay": 0.5]
            let dock = DockDomain(original)
            try await dock.service().apply(delay: AppSettingsStore.neverWakeDelay)
            let suite = "NativeDockVariantTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppSettingsStore(defaults: defaults)
            store.setNativeDockRequestedDelay(AppSettingsStore.neverWakeDelay)
            func makeCoordinator() -> SettingsCoordinator {
                SettingsCoordinator(
                    store: store,
                    drawerStore: DrawerStore(defaults: defaults, readDockTiles: { nil }),
                    launchAtLoginService: LaunchServiceStub(state: .off),
                    nativeDockPreferencesService: dock.service(defaults: defaults),
                    updateService: UpdateControlStub(),
                    hotKeyRegistrar: { _ in .registered }
                )
            }
            var coordinator = makeCoordinator()
            if scenario != "initial" {
                dock.failsRestoration = true
                let error = await coordinator.startNativeDockSession(recovering: { [dock.service()] })
                XCTAssertNotNil(error)
                let terminationError = await coordinator.finishNativeDockSession()
                XCTAssertNil(terminationError)
                XCTAssertEqual(dock.values["autohide-delay"] as? Double, AppSettingsStore.neverWakeDelay)
                dock.failsRestoration = false
                if scenario == "restart" { coordinator = makeCoordinator() }
            }
            let startupError =
                if scenario == "resume" {
                    await coordinator.resumeNativeDockSession()
                } else {
                    await coordinator.startNativeDockSession(recovering: { [dock.service()] })
                }
            XCTAssertNil(startupError)
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, AppSettingsStore.neverWakeDelay)
            let terminationError = await coordinator.finishNativeDockSession()
            XCTAssertNil(terminationError)
            XCTAssertEqual(dock.values as NSDictionary, original as NSDictionary)
            let remainingExternalChanges = try await dock.service().restoreAutohidePreferences()
            XCTAssertFalse(remainingExternalChanges)
        }
    }

    func testMinimizeReaderUsesCurrentValuesAndDefaultsWithoutWriting() async {
        let dock = DockDomain()
        let service = dock.service()
        let missing = await service.currentMinimizePreferences()
        XCTAssertEqual(missing, DockMinimizePreferences(effect: .genie, intoApplication: false))
        dock.values = ["mineffect": "scale", "minimize-to-application": NSNumber(value: true)]
        let changed = await service.currentMinimizePreferences()
        XCTAssertEqual(changed, DockMinimizePreferences(effect: .scale, intoApplication: true))
        dock.values["mineffect"] = "unknown"
        let unknown = await service.currentMinimizePreferences()
        XCTAssertEqual(unknown?.effect, .genie)
        XCTAssertEqual(dock.restarts, 0)
        XCTAssertEqual(dock.values["mineffect"] as? String, "unknown")
    }

    func testMinimizeReaderReturnsNilOnReadFailureAndSkipsSandboxReads() async {
        let dock = DockDomain()
        let failed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in XCTFail("읽기에서 시스템 명령 실행 금지") },
            defaults: UserDefaults(suiteName: dock.suite)!,
            readDockValue: { _ in throw TestError.failed }
        )
        let failedResult = await failed.currentMinimizePreferences()
        XCTAssertNil(failedResult)
        let sandboxed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            runner: { _, _ in XCTFail("샌드박스에서 시스템 명령 실행 금지") },
            defaults: UserDefaults(suiteName: dock.suite)!,
            readDockValue: { _ in
                XCTFail("샌드박스에서 Dock 읽기 금지")
                return nil
            }
        )
        let sandboxResult = await sandboxed.currentMinimizePreferences()
        XCTAssertNil(sandboxResult)
    }

    func testExternalDockEditAlsoDiscardsAnUncommittedFirstRunHideRequest() async throws {
        let dock = DockDomain(["autohide": false])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: dock.suite))
        let service = dock.service(defaults: defaults)
        try await service.apply(delay: AppSettingsStore.neverWakeDelay)
        dock.values["autohide-delay"] = 2

        let preservedExternalChange = try await service.restoreAutohidePreferences()
        XCTAssertTrue(preservedExternalChange)
        XCTAssertNil(AppSettingsStore(defaults: defaults).nativeDockRequestedDelay)
    }

    private final class DefaultsProbe: UserDefaults {
        enum Event: Equatable {
            case removed(String)
            case set(String)
            case synchronized
        }

        var events: [Event] = []

        override func set(_ value: Any?, forKey defaultName: String) {
            super.set(value, forKey: defaultName)
            events.append(.set(defaultName))
        }

        override func removeObject(forKey defaultName: String) {
            super.removeObject(forKey: defaultName)
            events.append(.removed(defaultName))
        }

        override func synchronize() -> Bool {
            guard super.synchronize() else { return false }
            events.append(.synchronized)
            return true
        }
    }

    /// 실제 Dock 명령을 실행하지 않고 쓰기 전후 실패와 재시작 횟수를 재현.
    // 시스템 작업은 직렬 큐에서 실행하고, 테스트는 작업 완료 후에만 값을 변경.
    private final class DockDomain: @unchecked Sendable {
        let suite = "NativeDockRestoreTests." + UUID().uuidString
        var values: [String: Any]
        var failBefore: String?
        var failAfter: String?
        var failsRestoration = false
        var restarts = 0

        init(_ values: [String: Any] = [:]) {
            self.values = values
        }

        deinit {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }

        @MainActor
        func service(defaults: UserDefaults? = nil) -> NativeDockPreferencesService {
            NativeDockPreferencesService(
                sandbox: SandboxEnvironment(isSandboxed: false),
                runner: { try self.run($0, $1) },
                defaults: defaults ?? UserDefaults(suiteName: suite)!,
                readDockValue: { self.values[$0] },
                restoreDockValue: { key, value in
                    if self.failsRestoration { throw TestError.failed }
                    self.values[key] = value
                }
            )
        }

        private func run(_ executable: String, _ arguments: [String]) throws {
            if executable == "/usr/bin/killall", arguments == ["Dock"] {
                if failBefore == "restart" { throw TestError.failed }
                restarts += 1
                return
            }
            guard executable == "/usr/bin/defaults", arguments.count == 5,
                arguments[0] == "write", arguments[1] == "com.apple.dock"
            else { throw TestError.failed }
            let key = arguments[2]
            if failBefore == key { throw TestError.failed }
            switch arguments[3] {
            case "-bool":
                values[key] = NSNumber(value: try XCTUnwrap(Bool(arguments[4])))
            case "-float":
                values[key] = NSNumber(value: try XCTUnwrap(Float(arguments[4])))
            case "-int":
                values[key] = NSNumber(value: try XCTUnwrap(Int(arguments[4])))
            case "-string":
                values[key] = arguments[4]
            default: throw TestError.failed
            }
            if failAfter == key { throw TestError.failed }
        }
    }

    private func assertDockFailure(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async throws {
        do {
            try await operation()
            XCTFail("주입한 Dock 명령 오류가 전달되어야 함", file: file, line: line)
        } catch TestError.failed {}
    }

    func testHideToggleRestoresSizePositionDelayAndMagnificationAcrossCycles() async {
        let dock = DockDomain([
            "autohide": true, "autohide-delay": 0.7, "orientation": "left",
            "tilesize": 48, "magnification": true,
        ])
        let defaults = UserDefaults(suiteName: dock.suite)!
        let store = AppSettingsStore(defaults: defaults)
        let coordinator = SettingsCoordinator(
            store: store,
            drawerStore: DrawerStore(defaults: defaults, readDockTiles: { nil }),
            launchAtLoginService: LaunchServiceStub(state: .off),
            nativeDockPreferencesService: dock.service(defaults: defaults),
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered },
            startMenuHotKeyRegistrar: { _ in .registered }
        )
        for _ in 0..<2 {
            let hidden = await coordinator.setNativeDockHidden(true)
            XCTAssertNil(hidden.error)
            XCTAssertEqual(dock.values["tilesize"] as? Int, 1)
            XCTAssertEqual(dock.values["orientation"] as? String, "bottom")
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, 999)
            XCTAssertEqual(dock.values["magnification"] as? Bool, false)

            let restored = await coordinator.setNativeDockHidden(false)
            XCTAssertNil(restored.error)
            XCTAssertEqual(dock.values["autohide"] as? Bool, true)
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, 0.7)
            XCTAssertEqual(dock.values["orientation"] as? String, "left")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 48)
            XCTAssertEqual(dock.values["magnification"] as? Bool, true)
            XCTAssertFalse(store.hidesNativeDock)
        }
        XCTAssertEqual(dock.restarts, 4)

        let moved = await coordinator.applyDockPosition(.right)
        XCTAssertNil(moved)
        XCTAssertEqual(coordinator.dockPosition, .right)
        XCTAssertEqual(dock.values["orientation"] as? String, "right")
        let hiddenAgain = await coordinator.setNativeDockHidden(true)
        XCTAssertNil(hiddenAgain.error)
        let rejected = await coordinator.applyDockPosition(.left)
        XCTAssertNotNil(rejected)
        XCTAssertEqual(dock.values["orientation"] as? String, "bottom")
        let finished = await coordinator.finishNativeDockSession()
        XCTAssertNil(finished)
        XCTAssertEqual(dock.values["orientation"] as? String, "right")
    }

    func testPositionSelectionPersistsWithoutChangingOtherDockPreferences() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": 0.7, "tilesize": 48, "magnification": true])
        let service = dock.service()
        for position in NativeDockPosition.allCases {
            var recommendations = NativeDockRecommendations(
                autoHideDelay: nil,
                minimizeEffectScale: false,
                minimizeIntoAppIcon: false
            )
            recommendations.position = position
            XCTAssertFalse(recommendations.isEmpty)
            try await service.apply(recommendations: recommendations)
            let actual = await service.currentPosition()
            XCTAssertEqual(actual, position)
            _ = try await service.restoreAutohidePreferences()
            XCTAssertEqual(dock.values["orientation"] as? String, position.rawValue)
            XCTAssertEqual(dock.values["autohide"] as? Bool, false)
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, 0.7)
            XCTAssertEqual(dock.values["tilesize"] as? Int, 48)
            XCTAssertEqual(dock.values["magnification"] as? Bool, true)
        }
        XCTAssertEqual(dock.restarts, 3)
    }

    func testPositionAfterFailedHidePersistsWhileOtherDockPreferencesRestore() async {
        let original: [String: Any] = [
            "autohide": false, "autohide-delay": 0.7, "orientation": "left",
            "tilesize": 48, "magnification": true,
        ]
        let dock = DockDomain(original)
        let defaults = UserDefaults(suiteName: dock.suite)!
        let store = AppSettingsStore(defaults: defaults)
        store.setNativeDockRequestedDelay(nil)
        let coordinator = SettingsCoordinator(
            store: store,
            drawerStore: DrawerStore(defaults: defaults, readDockTiles: { nil }),
            launchAtLoginService: LaunchServiceStub(state: .off),
            nativeDockPreferencesService: dock.service(defaults: defaults),
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered }
        )
        dock.failBefore = "restart"
        let hidden = await coordinator.setNativeDockHidden(true)
        XCTAssertNotNil(hidden.error)
        XCTAssertFalse(store.hidesNativeDock)
        dock.failBefore = nil
        for position in [NativeDockPosition.right, .bottom] {
            let error = await coordinator.applyDockPosition(position)
            XCTAssertNil(error)
            XCTAssertEqual(coordinator.dockPosition, position)
        }
        let error = await coordinator.finishNativeDockSession()
        XCTAssertNil(error)
        var expected = original
        expected["orientation"] = "bottom"
        XCTAssertEqual(dock.values as NSDictionary, expected as NSDictionary)
    }

    func testPositionFailureKeepsRecoverablePreferencesBeforeAndAfterItsWrite() async throws {
        for failure in ["restore", "beforeWrite", "afterWrite"] {
            let original: [String: Any] = [
                "autohide": false, "autohide-delay": 0.7, "orientation": "left",
                "tilesize": 48, "magnification": true,
            ]
            let dock = DockDomain(original)
            dock.failBefore = "restart"
            try await assertDockFailure { try await dock.service().apply(delay: AppSettingsStore.neverWakeDelay) }
            dock.failBefore = failure == "beforeWrite" ? "orientation" : nil
            dock.failAfter = failure == "afterWrite" ? "orientation" : nil
            dock.failsRestoration = failure == "restore"
            var position = NativeDockRecommendations(
                autoHideDelay: nil,
                minimizeEffectScale: false,
                minimizeIntoAppIcon: false
            )
            position.position = .right
            try await assertDockFailure { try await dock.service().apply(recommendations: position) }
            XCTAssertEqual(
                dock.values["orientation"] as? String,
                failure == "restore" ? "bottom" : failure == "beforeWrite" ? "left" : "right"
            )
            dock.failBefore = nil
            dock.failAfter = nil
            dock.failsRestoration = false
            if failure == "restore" { try await dock.service().apply(recommendations: position) }
            _ = try await dock.service().restoreAutohidePreferences()
            var expected = original
            if failure != "beforeWrite" { expected["orientation"] = "right" }
            XCTAssertEqual(dock.values as NSDictionary, expected as NSDictionary)
        }
    }

    func testPositionReaderHandlesMissingInvalidAndUnreadablePreferences() async {
        let dock = DockDomain()
        let service = dock.service()
        let missing = await service.currentPosition()
        XCTAssertEqual(missing, .bottom)
        for value in ["unknown", 42] as [Any] {
            dock.values["orientation"] = value
            let invalid = await service.currentPosition()
            XCTAssertNil(invalid)
        }
        let unreadable = NativeDockPreferencesService(
            readDockValue: { _ in throw TestError.failed }
        )
        let failed = await unreadable.currentPosition()
        XCTAssertNil(failed)
        let sandboxed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            readDockValue: { _ in
                XCTFail("샌드박스에서 Dock 읽기 금지")
                return "left"
            }
        )
        let blocked = await sandboxed.currentPosition()
        XCTAssertNil(blocked)
    }

    func testRepeatedApplicationsRestoreOriginalValuesAndPlistTypesAcrossRelaunch() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": NSNumber(value: 3)])
        try await dock.service().apply(delay: 0.3)
        try await dock.service().apply(delay: 0.7)
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        let enabled = try XCTUnwrap(dock.values["autohide"] as? NSNumber)
        let delay = try XCTUnwrap(dock.values["autohide-delay"] as? NSNumber)
        XCTAssertEqual(CFGetTypeID(enabled), CFBooleanGetTypeID())
        XCTAssertFalse(enabled.boolValue)
        XCTAssertEqual(CFGetTypeID(delay), CFNumberGetTypeID())
        XCTAssertFalse(CFNumberIsFloatType(delay))
        XCTAssertEqual(delay.intValue, 3)
    }

    func testRestoreRemovesInitiallyAbsentKeysAndKeepsOtherDockPreferences() async throws {
        let dock = DockDomain(["orientation": "left", "mineffect": "genie"])
        try await dock.service().apply(
            recommendations: NativeDockRecommendations(
                autoHideDelay: 0.3,
                minimizeEffectScale: true,
                minimizeIntoAppIcon: true
            )
        )
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertNil(dock.values["autohide"])
        XCTAssertNil(dock.values["autohide-delay"])
        XCTAssertEqual(dock.values["mineffect"] as? String, "scale")
        XCTAssertEqual(dock.values["minimize-to-application"] as? Bool, true)
        XCTAssertEqual(dock.values["orientation"] as? String, "left")
    }

    func testNeverWakeReplacesAndRestoresAppearanceAcrossModeChangesAndQuit() async throws {
        for nextDelay in [0.5, AppSettingsStore.neverHideDelay] {
            let dock = DockDomain(["orientation": "left", "tilesize": 52])
            let service = dock.service()
            try await service.apply(delay: AppSettingsStore.neverWakeDelay)
            XCTAssertEqual(dock.values["orientation"] as? String, "bottom")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 1)
            XCTAssertEqual(dock.values["magnification"] as? Bool, false)
            dock.values["tilesize"] = 42
            try await service.apply(delay: nextDelay)
            XCTAssertEqual(dock.values["orientation"] as? String, "left")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 42)
            XCTAssertNil(dock.values["magnification"])
            try await service.apply(delay: AppSettingsStore.neverWakeDelay)
            let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
            XCTAssertFalse(preservedExternalChange)
            XCTAssertEqual(dock.values["orientation"] as? String, "left")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 42)
            XCTAssertNil(dock.values["magnification"])
            XCTAssertEqual(dock.restarts, 4)
        }
    }

    func testPartialCompactDockWriteRecoversAfterRelaunch() async throws {
        let dock = DockDomain(["orientation": "right", "magnification": true])
        dock.failAfter = "tilesize"
        try await assertDockFailure { try await dock.service().apply(delay: AppSettingsStore.neverWakeDelay) }
        dock.failAfter = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.values["orientation"] as? String, "right")
        XCTAssertNil(dock.values["tilesize"])
        XCTAssertEqual(dock.values["magnification"] as? Bool, true)
        XCTAssertNil(dock.values["autohide-delay"])
    }

    func testRestorePreservesOnlyTheExternallyChangedKey() async throws {
        let externalDelay = DockDomain(["autohide": false])
        try await externalDelay.service().apply(delay: 0.3)
        externalDelay.values["autohide-delay"] = 4
        let preservedDelay = try await externalDelay.service().restoreAutohidePreferences()
        XCTAssertTrue(preservedDelay)
        XCTAssertEqual(externalDelay.values["autohide-delay"] as? Int, 4)
        XCTAssertEqual(externalDelay.values["autohide"] as? Bool, false)

        let externalAutohide = DockDomain(["autohide-delay": 3])
        try await externalAutohide.service().apply(delay: 0.3)
        externalAutohide.values["autohide"] = false
        let preservedAutohide = try await externalAutohide.service().restoreAutohidePreferences()
        XCTAssertTrue(preservedAutohide)
        XCTAssertEqual(externalAutohide.values["autohide"] as? Bool, false)
        XCTAssertEqual(externalAutohide.values["autohide-delay"] as? Int, 3)
    }

    func testApplyAfterExternalEditUsesTheNewValueAsTheRestoreBaseline() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": 1])
        try await dock.service().apply(delay: 0.3)
        dock.values["autohide-delay"] = 4
        try await dock.service().apply(delay: 0.6)
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 4)
    }

    func testFailedSecondWriteRestoresTheBaselineAfterRelaunchWhetherOrNotItLanded() async throws {
        for writeLanded in [false, true] {
            let dock = DockDomain(["autohide": false, "autohide-delay": 3])
            try await dock.service().apply(delay: 0.3)
            if writeLanded {
                dock.failAfter = "autohide-delay"
            } else {
                dock.failBefore = "autohide-delay"
            }
            try await assertDockFailure { try await dock.service().apply(delay: 0.7) }
            XCTAssertEqual(dock.values["autohide-delay"] as? Float, writeLanded ? 0.7 : 0.3)
            dock.failBefore = nil
            dock.failAfter = nil
            let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
            XCTAssertFalse(preservedExternalChange)
            XCTAssertEqual(dock.values["autohide"] as? Bool, false)
            XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
        }
    }

    func testFirstPartialApplicationRestoresTheOnlyWriteThatLanded() async throws {
        let dock = DockDomain(["autohide-delay": 3])
        dock.failBefore = "autohide-delay"
        try await assertDockFailure { try await dock.service().apply(delay: 0.3) }
        XCTAssertEqual(dock.values["autohide"] as? Bool, true)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
        dock.failBefore = nil
        _ = try await dock.service().restoreAutohidePreferences()
        XCTAssertNil(dock.values["autohide"])
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
    }

    func testFailedRestoreRestartIsRetriedAfterRelaunch() async throws {
        let dock = DockDomain(["autohide": false])
        try await dock.service().apply(delay: 0.3)
        dock.failBefore = "restart"
        try await assertDockFailure { _ = try await dock.service().restoreAutohidePreferences() }
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertNil(dock.values["autohide-delay"])
        dock.failBefore = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.restarts, 2)
        _ = try await dock.service().restoreAutohidePreferences()
        XCTAssertEqual(dock.restarts, 2)
    }

    func testRestoreRetryLeavesRelinquishedKeyAloneEvenIfItsValueMatchesOurWriteAgain() async throws {
        let dock = DockDomain(["autohide-delay": 3])
        try await dock.service().apply(delay: 0.3)
        dock.values["autohide"] = false
        dock.failBefore = "restart"
        try await assertDockFailure { _ = try await dock.service().restoreAutohidePreferences() }
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)

        dock.values["autohide"] = true
        dock.failBefore = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertTrue(preservedExternalChange)
        XCTAssertEqual(dock.values["autohide"] as? Bool, true)
        XCTAssertEqual(dock.restarts, 2)
    }

    func testRelaunchRestoresBothWritesAfterApplyRestartFails() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": 3])
        dock.failBefore = "restart"
        try await assertDockFailure { try await dock.service().apply(delay: 0.3) }
        XCTAssertEqual(dock.values["autohide"] as? Bool, true)
        XCTAssertEqual(dock.values["autohide-delay"] as? Float, 0.3)
        XCTAssertEqual(dock.restarts, 0)

        dock.failBefore = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
        XCTAssertEqual(dock.restarts, 1)
    }

    func testOnlyExternalEditDisablesAndSynchronizesDockHidingBeforeRemovingTheRestoreJournal() async throws {
        let requestKey = AppSettingsStore.requestedNativeDockDelayKey
        let journalKey = TaskbarIdentity.releaseID + ".autoHide.nativeDock.restoreJournal"
        for externalEdit in [false, true] {
            let dock = DockDomain(["autohide": false])
            let defaults = try XCTUnwrap(DefaultsProbe(suiteName: dock.suite))
            defaults.set(0.3, forKey: requestKey)
            let service = dock.service(defaults: defaults)
            try await service.apply(delay: 0.3)
            if externalEdit { dock.values["autohide-delay"] = 2 }
            defaults.events = []

            let preservedExternalChange = try await service.restoreAutohidePreferences()
            XCTAssertEqual(preservedExternalChange, externalEdit)
            let journalRemoval = try XCTUnwrap(defaults.events.firstIndex(of: .removed(journalKey)))
            if externalEdit {
                let requestRemoval = try XCTUnwrap(defaults.events.firstIndex(of: .set(requestKey)))
                let firstSyncAfterRemoval = try XCTUnwrap(
                    defaults.events.indices.first {
                        $0 > requestRemoval && defaults.events[$0] == .synchronized
                    }
                )
                XCTAssertLessThan(firstSyncAfterRemoval, journalRemoval)
                XCTAssertEqual(defaults.double(forKey: requestKey), AppSettingsStore.neverHideDelay)
            } else {
                XCTAssertFalse(defaults.events.contains(.removed(requestKey)))
                XCTAssertEqual(defaults.object(forKey: requestKey) as? Double, 0.3)
            }
        }
    }

}

private final class SettingsDiagnosticsSpy: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [TelemetryDiagnostic] = []

    var events: [TelemetryDiagnostic] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    func record(_ event: TelemetryDiagnostic) {
        lock.lock()
        defer { lock.unlock() }
        recorded.append(event)
    }
}
