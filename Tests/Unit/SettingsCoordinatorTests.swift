import Carbon.HIToolbox
import Combine
import SwiftUI
import XCTest

@MainActor
final class SettingsCoordinatorTests: XCTestCase {
    func testDockSelectionAppendsInDockOrderWithoutReplacingStartPinsOrConcurrentChanges() async throws {
        let suite = "DockPinTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let finder = FinderTaskbarPolicy.bundleID
        let editor = "com.apple.TextEdit"
        let calc = "com.apple.calculator"
        defaults.set(["start.only"], forKey: "drawerBundleIDs")
        let kept = KeptAppStore(defaults: defaults)
        kept.replace(with: ["existing", "other"])
        var tiles: [Any]?
        let drawer = DrawerStore(defaults: defaults) { tiles }
        let coordinator = makeCoordinator(drawer: drawer, kept: kept)
        let unavailable = await coordinator.dockAppsForPinning()
        XCTAssertNil(unavailable)
        tiles = []
        let empty = await coordinator.dockAppsForPinning()
        XCTAssertEqual(empty, [])

        let ids = [editor, "existing", finder, TaskbarIdentity.bundleID, "missing.example.taskbar", calc, editor]
        tiles = ids.map { ["tile-type": "file-tile", "tile-data": ["bundle-identifier": $0]] }
        tiles?.append(["tile-type": "directory-tile"])
        let result = await coordinator.dockAppsForPinning()
        let apps = try XCTUnwrap(result)
        XCTAssertEqual(apps.map(\.id), [editor, finder, calc])
        XCTAssertEqual(kept.bundleIDs, ["existing", "other"])
        XCTAssertTrue(coordinator.pinDockApps(apps, selected: []))
        XCTAssertEqual(kept.bundleIDs, ["existing", "other"])

        kept.reorder(draggedID: "other", relativeTo: "existing", after: false)
        kept.add("concurrent")
        let selected: Set<String> = [calc, editor, "not.offered"]
        for _ in 0..<2 {
            XCTAssertTrue(coordinator.pinDockApps(apps, selected: selected))
            XCTAssertEqual(kept.bundleIDs, ["other", "existing", "concurrent", editor, calc])
        }
        let remaining = await coordinator.dockAppsForPinning()
        XCTAssertEqual(remaining?.map(\.id), [finder])
        XCTAssertEqual(KeptAppStore(defaults: defaults).bundleIDs, kept.bundleIDs)
        XCTAssertEqual(drawer.bundleIDs, ["start.only"])
        XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs"), ["start.only"])
        XCTAssertNil(defaults.object(forKey: "drawerDisplayOrder"))
    }

    func testDockSelectionRechecksTheSelectedBundleBeforeSavingAnyPins() throws {
        let suite = "DockPinReplacement.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = KeptAppStore(defaults: defaults)
        kept.replace(with: ["original"])
        let coordinator = makeCoordinator(kept: kept)
        let finder = try XCTUnwrap(StartMenuApp.installed(bundleID: FinderTaskbarPolicy.bundleID))
        let files = FileManager.default
        let url = files.temporaryDirectory.appendingPathComponent(suite + ".app")
        let executable = url.appendingPathComponent("Contents/MacOS/Example")
        try files.createDirectory(at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        try Data().write(to: executable)
        try files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        func writeInfo(_ id: String) throws {
            let info = [
                "CFBundleIdentifier": id, "CFBundlePackageType": "APPL",
                "CFBundleName": "Example", "CFBundleExecutable": "Example",
            ]
            try PropertyListEncoder().encode(info).write(to: url.appendingPathComponent("Contents/Info.plist"))
        }

        try writeInfo("example.selected")
        let app = try XCTUnwrap(StartMenuApp.installed(at: url))
        let selected: Set<String> = [finder.id, app.id]
        try writeInfo("example.replacement")
        XCTAssertFalse(coordinator.pinDockApps([finder, app], selected: selected))
        XCTAssertEqual(kept.bundleIDs, ["original"])

        try writeInfo(app.id)
        try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: executable.path)
        XCTAssertFalse(coordinator.pinDockApps([finder, app], selected: selected))
        try files.removeItem(at: executable)
        XCTAssertFalse(coordinator.pinDockApps([finder, app], selected: selected))
        try files.createDirectory(at: executable, withIntermediateDirectories: false)
        XCTAssertFalse(coordinator.pinDockApps([finder, app], selected: selected))
        XCTAssertEqual(KeptAppStore(defaults: defaults).bundleIDs, ["original"])
        XCTAssertTrue(coordinator.pinDockApps([finder, app], selected: [finder.id]))
        XCTAssertEqual(kept.bundleIDs, ["original", finder.id])
    }

    func testDockSelectionRejectsMissingAppAndOversizedListWithoutPartialWrites() throws {
        let suite = "DockPinLimits.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let kept = KeptAppStore(defaults: defaults)
        kept.replace(with: ["original"])
        let coordinator = makeCoordinator(kept: kept)
        let finder = try XCTUnwrap(StartMenuApp.installed(bundleID: FinderTaskbarPolicy.bundleID))
        let missing = StartMenuApp(bundleID: "missing", name: "Missing", url: URL(fileURLWithPath: "/\(suite).app"))
        XCTAssertFalse(coordinator.pinDockApps([finder, missing], selected: [finder.id, missing.id]))
        XCTAssertEqual(kept.bundleIDs, ["original"])
        let almostFull = (0..<199).map { "app.\($0)" }
        kept.replace(with: almostFull)
        let editor = try XCTUnwrap(StartMenuApp.installed(bundleID: "com.apple.TextEdit"))
        XCTAssertFalse(coordinator.pinDockApps([finder, editor], selected: [finder.id, editor.id]))
        XCTAssertEqual(kept.bundleIDs, almostFull)
        XCTAssertTrue(coordinator.pinDockApps([finder], selected: [finder.id]))
        XCTAssertFalse(coordinator.pinDockApps([editor], selected: [editor.id]))
        XCTAssertEqual(KeptAppStore(defaults: defaults).bundleIDs, almostFull + [finder.id])
    }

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

        dockIDs = (0...200).map { "example.\($0)" }
        try coordinator.resetTaskbarSettings().get()
        XCTAssertEqual(pins.bundleIDs, ["example.custom", "example.first", "example.second"])
        XCTAssertEqual(defaults.stringArray(forKey: "drawerDisplayOrder"), pins.bundleIDs)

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
        launch.setError = SettingsTestError.failed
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

    func makeCoordinator(
        store: AppSettingsStore? = nil,
        drawer: DrawerStore? = nil,
        kept: KeptAppStore? = nil,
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
            keptAppStore: kept,
            recentAppStore: recent,
            launchAtLoginService: launch ?? LaunchServiceStub(state: .off),
            nativeDockPreferencesService: native ?? NativeDockServiceStub(),
            updateService: updates ?? UpdateControlStub(),
            hotKeyRegistrar: hotKeys ?? { _ in .registered },
            startMenuHotKeyRegistrar: startMenuHotKeys ?? { _ in .registered }
        )
    }

    func makeDrawer() -> DrawerStore {
        let suite = "SettingsCoordinatorDrawerTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return DrawerStore(defaults: defaults, readDockTiles: { nil })
    }

    func makeStore(
        launchAtLogin: Bool = false,
        nativeDelay: Double = AppSettingsStore.defaultNativeDockAutoHideDelay
    ) -> AppSettingsStore {
        let suite = "SettingsCoordinatorTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        defaults.set(launchAtLogin, forKey: "io.github.kimchanhyung98.taskbar.launchAtLogin")
        defaults.set(nativeDelay, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")
        return AppSettingsStore(defaults: defaults)
    }
    func testNativeDockRestoreFailureIsRecordedOnlyForTheOriginalTask() async {
        let diagnostics = observeDiagnostics()
        let native = NativeDockServiceStub()
        native.restoreError = SettingsTestError.failed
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

    func observeDiagnostics() -> SettingsDiagnosticsSpy {
        let spy = SettingsDiagnosticsSpy()
        let observer = TaskbarDiagnostics.observe { event, _ in spy.record(event) }
        addTeardownBlock { TaskbarDiagnostics.removeObserver(observer) }
        return spy
    }

}

@MainActor
final class LaunchServiceStub: LaunchAtLoginServicing {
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
final class NativeDockServiceStub: NativeDockPreferencesServicing {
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

@MainActor
final class UpdateControlStub: UpdateControlling {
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

enum SettingsTestError: Error {
    case failed
}

final class SettingsDiagnosticsSpy: @unchecked Sendable {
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
