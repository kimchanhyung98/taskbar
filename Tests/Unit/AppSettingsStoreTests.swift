import AppKit
import Combine
import XCTest

@MainActor
final class AppSettingsStoreTests: XCTestCase {
    func testExplicitResetReplacesUnrecognizedStoredModesAndClearsUnreadableShortcut() {
        let defaults = makeDefaults()
        let prefix = TaskbarIdentity.releaseID + "."
        let modes = [
            "appearance": "system",
            "taskbarScreen.mode": "allScreens",
            "taskbarScreen.buttonScope": "allDisplays",
            "taskbarDesktopScope": "currentDesktop",
            "taskbarAlignment": "center",
            "taskbarCombineMode": "always",
            "taskbarOverflowMode": "menu",
            "startMenuStyle": "windows11",
        ]
        for key in modes.keys { defaults.set("futureMode", forKey: prefix + key) }
        let shortcutKey = prefix + "hotKey.edgeAutoHideMode"
        defaults.set(["keyCode": 40, "modifiers": Int(UInt32.max) + 1, "glyphs": "K"], forKey: shortcutKey)

        let store = AppSettingsStore(defaults: defaults)
        XCTAssertNil(store.edgeToggleShortcut)
        XCTAssertNotNil(defaults.dictionary(forKey: shortcutKey))
        for key in modes.keys { XCTAssertEqual(defaults.string(forKey: prefix + key), "futureMode") }

        store.applyThemeDefaults(store.theme)
        for (key, value) in modes { XCTAssertEqual(defaults.string(forKey: prefix + key), value) }
        XCTAssertNil(defaults.object(forKey: shortcutKey))
    }

    func testDismissingFirstRunKeepsRecommendedAndSettingsChoiceSupersedesPendingGuide() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        store.prepareThemeForFreshInstall(lineage: .pristine)
        store.finishFirstRunTheme(nil)
        let dismissed = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(dismissed.isFirstRunThemePending)
        XCTAssertEqual(dismissed.theme, .recommended)
        XCTAssertEqual(dismissed.dockPanelHeight.points, 30)
        XCTAssertFalse(dismissed.windowPreviewsEnabled)
        XCTAssertFalse(dismissed.isThemeCustomized)
        XCTAssertFalse(dismissed.showsTaskTitles)

        let pending = AppSettingsStore(defaults: makeDefaults())
        pending.prepareThemeForFreshInstall(lineage: .pristine)
        pending.applyThemeDefaults(.windows10)
        pending.finishFirstRunTheme(.windows11)
        XCTAssertFalse(pending.isFirstRunThemePending)
        XCTAssertEqual(pending.theme, .windows10)
    }

    func testUpgradedProfilesKeepSeparateButtonsAndCustomSettingsSurviveRestart() {
        let defaults = makeDefaults()
        defaults.set("windows10", forKey: TaskbarIdentity.releaseID + ".startMenuStyle")
        let store = AppSettingsStore(defaults: defaults)
        store.prepareThemeForFreshInstall(lineage: .priorUse)
        XCTAssertEqual(store.taskbarCombineMode, .never)
        XCTAssertEqual(store.taskbarAlignment, .left)
        XCTAssertTrue(store.isThemeCustomized)
        store.applyThemeDefaults(.windows11)
        XCTAssertFalse(store.isThemeCustomized)
        let standard = GlobalHotKeyShortcut.edgeAutoHideMode
        store.setEdgeToggleShortcut(
            .init(keyCode: standard.keyCode, carbonModifiers: standard.carbonModifiers, glyphs: standard.displayGlyphs)
        )
        XCTAssertFalse(store.isThemeCustomized)
        store.setTaskbarAlignment(.left)
        store.setTaskbarCombineMode(.whenFull)
        store.setShowsBadges(false)
        store.setUsesGlassBackground(false)
        let restarted = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(restarted.taskbarAlignment, .left)
        XCTAssertEqual(restarted.taskbarCombineMode, .whenFull)
        XCTAssertFalse(restarted.showsBadges)
        XCTAssertFalse(restarted.usesGlassBackground)
        XCTAssertTrue(restarted.isThemeCustomized)
        restarted.applyThemeDefaults(.windows10)
        XCTAssertTrue(restarted.showsBadges)
        XCTAssertTrue(restarted.usesGlassBackground)
        XCTAssertFalse(restarted.isThemeCustomized)
    }

    func testFirstRunThemeChoiceSurvivesInterruptedSetupWithSameDefaultsAsRestore() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        store.prepareThemeForFreshInstall(lineage: .pristine)
        XCTAssertTrue(store.isFirstRunThemePending)
        XCTAssertEqual(store.theme, .recommended)
        XCTAssertEqual(store.dockPanelHeight.points, 30)
        XCTAssertEqual(store.startIcon, "apps")
        XCTAssertFalse(store.windowPreviewsEnabled)
        XCTAssertEqual(store.taskbarScreenPlacement, .mainDisplay)

        let restarted = AppSettingsStore(defaults: defaults)
        restarted.prepareThemeForFreshInstall(lineage: .priorUse)
        XCTAssertTrue(restarted.isFirstRunThemePending)
        restarted.finishFirstRunTheme(.windows10)

        let completed = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(completed.isFirstRunThemePending)
        XCTAssertEqual(completed.theme, .windows10)
        XCTAssertEqual(completed.startIcon, "win10")
        XCTAssertFalse(completed.showsTaskTitles)
        XCTAssertEqual(completed.startMenuColumns, 3)
        XCTAssertFalse(completed.taskbarPerDisplaySeedPending)
        XCTAssertEqual(completed.taskbarScreenPlacement, .allScreens)
        XCTAssertEqual(completed.displayButtonScope, .allDisplays)
        XCTAssertEqual(completed.taskbarCombineMode, .always)
        XCTAssertTrue(completed.windowLiftEnabled)
        XCTAssertTrue(completed.windowPreviewsEnabled)
        XCTAssertTrue(completed.badgeAttentionEnabled)
        XCTAssertFalse(completed.isThemeCustomized)
    }

    func testSwitchingBackAndReapplyingSameThemeRestoreItsDefaults() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        for theme in [TaskbarTheme.windows11, .recommended, .recommended, .windows10, .windows10, .windows11] {
            store.setDockPanelHeight(DockPanelHeight(clamping: 47))
            store.setShowsTaskTitles(theme == .windows11)
            store.setGroupTasksByApp(theme == .windows10)
            store.setTaskbarOverflowMode(theme == .windows10 ? .menu : .scroll)
            store.setWindowPreviewsEnabled(theme == .recommended)
            store.setTaskbarScreenPlacement(.followMouse)
            store.setStartMenuColumns(4)
            store.setRecentAppLimit(9)
            store.applyThemeDefaults(theme)

            let reloaded = AppSettingsStore(defaults: defaults)
            for settings in [store, reloaded] {
                XCTAssertEqual(settings.theme, theme)
                XCTAssertEqual(settings.dockPanelHeight.points, theme == .windows11 ? 40 : 30)
                XCTAssertEqual(settings.taskbarAlignment, theme == .windows11 ? .center : .left)
                XCTAssertEqual(settings.taskbarScreenPlacement, theme == .recommended ? .mainDisplay : .allScreens)
                XCTAssertEqual(settings.windowPreviewsEnabled, theme != .recommended)
                XCTAssertFalse(settings.showsTaskTitles)
                XCTAssertFalse(settings.isThemeCustomized)
                XCTAssertEqual(settings.groupTasksByApp, theme != .windows10)
                XCTAssertEqual(settings.taskbarOverflowMode, theme == .windows10 ? .scroll : .menu)
                XCTAssertEqual(settings.startMenuColumns, theme == .windows10 ? 3 : 5)
                XCTAssertEqual(settings.recentAppLimit, 5)
            }
        }
    }

    func testPresetStartIconsPersistAndManualChoicesRemainCustomUntilApplied() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        let png = Data([1, 2, 3])
        for (theme, expected) in [(TaskbarTheme.recommended, "apps"), (.windows10, "win10"), (.windows11, "win11")] {
            store.setStartIcon("png", png: png)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).startIcon, "png")
            store.applyThemeDefaults(theme)
            XCTAssertEqual(store.startIcon, expected)
            XCTAssertFalse(store.isThemeCustomized)
            XCTAssertEqual(store.startIconPNG, png)
            let reloaded = AppSettingsStore(defaults: defaults)
            XCTAssertEqual(reloaded.startIcon, expected)
            XCTAssertFalse(reloaded.isThemeCustomized)
            store.setStartIcon("menu")
            XCTAssertTrue(store.isThemeCustomized)
            store.setStartIcon(expected)
            XCTAssertFalse(store.isThemeCustomized)
        }
    }

    func testHiddenWindows10AppHistoryStaysHiddenUntilExplicitlyEnabledOrReset() {
        let defaults = makeDefaults()
        let prefix = TaskbarIdentity.releaseID + "."
        defaults.set("windows10", forKey: prefix + "startMenuStyle")
        defaults.set(false, forKey: prefix + "showRecentApps")
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(store.showFrequentApps)
        store.setShowFrequentApps(true)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).showFrequentApps)
        store.setShowFrequentApps(false)
        store.applyThemeDefaults(.windows10)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).showFrequentApps)
        store.applyThemeDefaults(.windows11)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).showFrequentApps)
    }

    func testExistingInstallWithoutAThemeKeyRetainsItsWindows11LayoutAndCustomPreviews() {
        let defaults = makeDefaults()
        let prefix = TaskbarIdentity.releaseID + "."
        defaults.set(true, forKey: prefix + "windowPreviewsEnabled")
        let store = AppSettingsStore(defaults: defaults)
        store.prepareThemeForFreshInstall(lineage: .priorUse)

        XCTAssertEqual(store.theme, .windows11)
        XCTAssertEqual(store.taskbarAlignment, .center)
        XCTAssertTrue(store.windowPreviewsEnabled)
        XCTAssertFalse(store.isFirstRunThemePending)
        XCTAssertNil(defaults.object(forKey: prefix + "startMenuStyle"))
    }

    func testStoredStartMenuStylesAndCustomOptionsSurviveUpgrade() {
        for theme in TaskbarTheme.allCases {
            let defaults = makeDefaults()
            let prefix = TaskbarIdentity.releaseID + "."
            defaults.set(theme.rawValue, forKey: prefix + "startMenuStyle")
            defaults.set("currentDesktop", forKey: prefix + "taskbarDesktopScope")
            defaults.set(36, forKey: prefix + "dockPanelHeight")
            defaults.set(4, forKey: prefix + "startMenuColumns")
            defaults.set(theme == .recommended, forKey: prefix + "windowPreviewsEnabled")
            let store = AppSettingsStore(defaults: defaults)

            store.prepareThemeForFreshInstall(lineage: .priorUse)

            XCTAssertFalse(store.isFirstRunThemePending)
            XCTAssertEqual(store.theme, theme)
            XCTAssertEqual(store.taskbarDesktopScope, .currentDesktop)
            XCTAssertEqual(store.dockPanelHeight.points, 36)
            XCTAssertEqual(store.startMenuColumns, 4)
            XCTAssertEqual(store.windowPreviewsEnabled, theme == .recommended)
            XCTAssertEqual(defaults.string(forKey: prefix + "startMenuStyle"), theme.rawValue)

            store.setTaskbarDesktopScope(.allDesktops)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarDesktopScope, .allDesktops)
            store.setTaskbarDesktopScope(.currentDesktop)
            XCTAssertEqual(defaults.string(forKey: prefix + "taskbarDesktopScope"), "currentDesktop")
        }
    }

    func testApplyingWindows11DefaultsPreservesAppListsOrderRecentHistoryAndExternalPreferences() {
        let defaults = makeDefaults()
        let prefix = TaskbarIdentity.releaseID + "."
        let recentIDs = (1...8).map { "example.app.\($0)" }
        let preserved: [String: Any] = [
            KeptAppStore.defaultsKey: ["com.apple.finder", "com.apple.Safari"],
            "drawerBundleIDs": ["com.apple.Safari"],
            "drawerDisplayOrder": ["com.apple.Safari"],
            "stripLiveOrder": ["a1", "b1", "a2"],
            "stripGroupedLiveOrder": ["b1", "a1", "a2"],
            "stripLiveOrderBootTime": 42,
            "stripKeptAppOrderV1": ["com.apple.finder", "com.apple.Safari"],
            "startMenuRecentBundleIDs": recentIDs,
            "AppleLanguages": ["ko"],
            "SUEnableAutomaticChecks": false,
            "SUAutomaticallyUpdate": false,
            prefix + "autoHide.nativeDock.restoreJournal": Data([1, 2, 3]),
        ]
        for (key, value) in preserved { defaults.set(value, forKey: key) }
        defaults.set("windows10", forKey: prefix + "startMenuStyle")
        let store = AppSettingsStore(defaults: defaults)
        store.setRecentAppLimit(8)
        let recent = RecentAppStore(limit: store.recentAppLimit, defaults: defaults)
        let recentSubscription = store.$recentAppLimit.sink { recent.setLimit($0) }
        defer { recentSubscription.cancel() }
        store.setLaunchAtLogin(true)
        store.setHasSeenWelcome(true)
        store.setNativeDockAutoHideDelay(2.4)
        store.setNativeDockRequestedDelay(AppSettingsStore.neverWakeDelay)
        store.setDockPanelHeight(DockPanelHeight(clamping: 48))
        store.setWindowLabelWidth(WindowLabelWidth(clamping: 250))
        store.setTitleFontSize(16)
        store.setTaskbarTransparency(80)
        store.setTaskbarDesktopScope(.allDesktops)
        store.setTaskbarOverflowMode(.scroll)
        store.setTaskbarScreenPlacement(.mainDisplay)
        store.setAppearanceMode(.dark)
        store.setShowMenuBarIcon(false)
        store.setShowsTaskTitles(true)
        store.setMarksWindowState(true)
        store.setBadgeAttentionEnabled(false)
        store.setStartMenuScale(140)
        store.setStartMenuFontSize(18)
        store.setStartMenuColumns(6)
        store.setShowRecentApps(false)
        store.setWindowLiftEnabled(false)
        store.setGeneralWindowLiftEnabled(true)
        store.setGroupTasksByApp(false)
        store.setFullscreenIntentEnabled(false)
        store.setWindowPreviewsEnabled(false)
        store.setEdgeAutoHideDelay(2.3)

        store.applyThemeDefaults(.windows11)

        XCTAssertEqual(store.dockPanelHeight.points, 40)
        XCTAssertEqual(store.windowLabelWidth, .default)
        XCTAssertEqual(store.titleFontSize, 12)
        XCTAssertEqual(store.taskbarTransparency, 50)
        XCTAssertEqual(store.taskbarDesktopScope, .currentDesktop)
        XCTAssertEqual(store.taskbarOverflowMode, .menu)
        XCTAssertEqual(store.taskbarScreenPlacement, .allScreens)
        XCTAssertEqual(store.appearanceMode, .system)
        XCTAssertTrue(store.showMenuBarIcon)
        XCTAssertFalse(store.showsTaskTitles)
        XCTAssertFalse(store.marksWindowState)
        XCTAssertTrue(store.badgeAttentionEnabled)
        XCTAssertEqual(store.theme, .windows11)
        XCTAssertEqual(store.startMenuScale, 100)
        XCTAssertEqual(store.startMenuFontSize, 13)
        XCTAssertEqual(store.startMenuColumns, 5)
        XCTAssertTrue(store.showRecentApps)
        XCTAssertTrue(store.windowLiftEnabled)
        XCTAssertFalse(store.generalWindowLiftEnabled)
        XCTAssertTrue(store.groupTasksByApp)
        XCTAssertTrue(store.fullscreenIntentEnabled)
        XCTAssertTrue(store.windowPreviewsEnabled)
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.firstRunEdgeAutoHideDelay)
        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)
        XCTAssertEqual(recent.bundleIDs, Array(recentIDs.prefix(5)))
        XCTAssertEqual(store.recentAppLimit, 5)
        XCTAssertTrue(store.launchAtLogin)
        XCTAssertTrue(store.hasSeenWelcome)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 2.4)
        XCTAssertEqual(store.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        let actual = defaults.dictionaryRepresentation().filter { preserved[$0.key] != nil }
        XCTAssertTrue(NSDictionary(dictionary: actual).isEqual(to: preserved))

        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.dockPanelHeight.points, 40)
        XCTAssertEqual(reloaded.theme, .windows11)
        XCTAssertEqual(reloaded.taskbarOverflowMode, .menu)
        XCTAssertFalse(reloaded.generalWindowLiftEnabled)
        XCTAssertTrue(reloaded.groupTasksByApp)
        XCTAssertTrue(reloaded.windowPreviewsEnabled)
        XCTAssertTrue(reloaded.badgeAttentionEnabled)
        XCTAssertEqual(reloaded.recentAppLimit, 5)
        XCTAssertEqual(reloaded.nativeDockRequestedDelay, AppSettingsStore.neverWakeDelay)
        let reloadedRecent = RecentAppStore(limit: reloaded.recentAppLimit, defaults: defaults)
        XCTAssertEqual(reloadedRecent.bundleIDs, Array(recentIDs.prefix(5)))
        reloadedRecent.setLimit(8)
        XCTAssertEqual(reloadedRecent.bundleIDs, recentIDs)
    }

    func testMenuBarVisibilityDefaultsOnAndPersistsWithoutChangingTaskbarVisibility() {
        let suite = "MenuBarVisibilityTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        let taskbarDelay = store.edgeAutoHideDelay
        XCTAssertTrue(store.showMenuBarIcon)

        store.setShowMenuBarIcon(false)
        let hidden = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(hidden.showMenuBarIcon)
        XCTAssertEqual(hidden.edgeAutoHideDelay, taskbarDelay)
        hidden.setShowMenuBarIcon(true)
        let visible = AppSettingsStore(defaults: defaults)
        XCTAssertTrue(visible.showMenuBarIcon)
        XCTAssertEqual(visible.edgeAutoHideDelay, taskbarDelay)
    }

    func testDesktopScopeDefaultsAndStoredChoicesPersist() {
        let defaults = makeDefaults()
        let key = TaskbarIdentity.releaseID + ".taskbarDesktopScope"
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.taskbarDesktopScope, .allDesktops)
        XCTAssertNil(defaults.object(forKey: key))

        store.setTaskbarDesktopScope(.currentDesktop)
        XCTAssertEqual(defaults.string(forKey: key), "currentDesktop")
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.taskbarDesktopScope, .currentDesktop)
        reloaded.setTaskbarDesktopScope(.allDesktops)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarDesktopScope, .allDesktops)
    }

    func testUnknownDesktopScopeUsesDefaultAndPreservesStoredValue() {
        let defaults = makeDefaults()
        let key = TaskbarIdentity.releaseID + ".taskbarDesktopScope"
        defaults.set("futureScope", forKey: key)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarDesktopScope, .allDesktops)
        XCTAssertEqual(defaults.string(forKey: key), "futureScope")
    }

    func testRecentAppPreferencesPersistWithoutCouplingDisplayAndRecording() {
        let suite = "RecentAppPreferencesTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.recentAppLimit, 5)
        XCTAssertTrue(store.showRecentApps)
        XCTAssertTrue(store.recordsAppUsage)

        store.setRecentAppLimit(12)
        store.setShowRecentApps(false)
        let hidden = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(hidden.recentAppLimit, 10)
        XCTAssertFalse(hidden.showRecentApps)
        XCTAssertTrue(hidden.recordsAppUsage)

        hidden.setRecentAppLimit(0)
        hidden.setRecordsAppUsage(false)
        hidden.setShowRecentApps(true)
        let paused = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(paused.recentAppLimit, 1)
        XCTAssertTrue(paused.showRecentApps)
        XCTAssertFalse(paused.recordsAppUsage)
    }

    func testStoredRecentLimitRejectsInvalidTypesAndClampsFiniteNumbers() {
        let cases: [(Any, Int)] = [
            (true, 5), ("8", 5), (Double.nan, 5), (Double.infinity, 5),
            (-Double.greatestFiniteMagnitude, 1), (Double.greatestFiniteMagnitude, 10),
            (0, 1), (11, 10), (3.6, 4),
        ]
        for (value, expected) in cases {
            let suite = "RecentAppLimitTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            defaults.set(value, forKey: TaskbarIdentity.releaseID + ".recentAppLimit")
            XCTAssertEqual(AppSettingsStore(defaults: defaults).recentAppLimit, expected)
        }
    }

    func testExistingProfileWithoutBadgeAttentionKeepsItOffUntilChanged() {
        let defaults = makeDefaults()
        let key = TaskbarIdentity.releaseID + ".badgeAttentionEnabled"
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(store.badgeAttentionEnabled)
        XCTAssertNil(defaults.object(forKey: key))

        store.setBadgeAttentionEnabled(true)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).badgeAttentionEnabled)
        store.setBadgeAttentionEnabled(false)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).badgeAttentionEnabled)
    }

    func testBadgeDisplayAndAttentionSettingsPersistIndependently() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertTrue(store.showsBadges)
        XCTAssertFalse(store.badgeAttentionEnabled)
        store.setShowsBadges(false)
        store.setBadgeAttentionEnabled(true)
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.showsBadges)
        XCTAssertTrue(reloaded.badgeAttentionEnabled)
        reloaded.setShowsBadges(true)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).badgeAttentionEnabled)
    }

    func testGeneralWindowAdjustmentDefaultsOffAndPersistsIndependently() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(store.generalWindowLiftEnabled)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.generalWindowLiftEnabled"))
        store.setGeneralWindowLiftEnabled(true)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).generalWindowLiftEnabled)
        XCTAssertFalse(store.windowLiftEnabled)
        store.setWindowLiftEnabled(true)
        store.setGeneralWindowLiftEnabled(false)
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(reloaded.generalWindowLiftEnabled)
        XCTAssertTrue(reloaded.windowLiftEnabled)
    }

    func testWindowLabelSizingDefaultsAndPersistence() {
        let defaults = makeDefaults()
        defaults.set("large", forKey: "io.github.kimchanhyung98.taskbar.dockSize")
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.chipLabelSizing, .default)
        store.setWindowLabelWidth(WindowLabelWidth(clamping: 213.6))
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.windowLabelWidth.points, 214)
        store.setWindowLabelWidth(.default)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.windowLabelWidth.points"), 171)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).chipLabelSizing, .default)
    }

    func testStoredWindowLabelWidthRejectsInvalidTypesAndClampsNumericValues() {
        let key = "io.github.kimchanhyung98.taskbar.windowLabelWidth.points"
        for invalid: Any in [true, "200", Double.nan, Double.infinity, -Double.infinity] {
            let defaults = makeDefaults()
            defaults.set(invalid, forKey: key)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).windowLabelWidth, .default)
        }
        for (raw, expected) in [(-10.0, 100.0), (180.5, 181), (500, 260)] {
            let defaults = makeDefaults()
            defaults.set(raw, forKey: key)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).windowLabelWidth.points, expected)
        }
    }

    func testLayoutHandlerBracketsPublicationAndUnchangedSizingIsSilent() {
        let store = AppSettingsStore(defaults: makeDefaults())
        var prepared = false
        var commits = 0
        var publications = 0
        store.layoutChangeHandler = { kind, mutation in
            XCTAssertEqual(kind, .labelWidth)
            prepared = true
            mutation()
            commits += 1
            prepared = false
        }
        let widthSubscription = store.$windowLabelWidth.dropFirst().sink { _ in
            XCTAssertTrue(prepared)
            publications += 1
        }
        defer { widthSubscription.cancel() }
        store.setWindowLabelWidth(.default)
        XCTAssertEqual(commits, 0)
        XCTAssertEqual(publications, 0)
        store.setWindowLabelWidth(WindowLabelWidth(clamping: 40))
        XCTAssertEqual(commits, 1)
        XCTAssertEqual(publications, 1)
    }

    /// 全新安装：Taskbar自己那条**默认常驻**（owner 2026-09-01），系统 Dock 的镜像种子仍是 1.0。
    func testFreshInstallDefaultsToAlwaysVisibleForTheTaskbar() {
        let defaults = makeDefaults()

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.neverHideDelay)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(store.edgeAutoHideDelay), 0)
        XCTAssertEqual(store.nativeDockAutoHideDelay, 1.0)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(store.nativeDockAutoHideDelay), 10)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.enabled"))
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.enabled"))
    }

    /// ⚠️ 默认改成常驻之后**最容易踩的一处**：remembered 必须仍是有限档。
    /// 它要是跟着变成 `-1`，⌥⇧⌘D 就是从常驻切到常驻——快捷键当场变成空操作。
    func testFreshInstallRemembersAFiniteDelayToToggleBackTo() {
        let defaults = makeDefaults()

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)
        XCTAssertNotEqual(store.lastEnabledEdgeAutoHideDelay, AppSettingsStore.neverHideDelay)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay, "常驻 → 自动隐藏")
        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.neverHideDelay, "再按一次切回常驻")
    }

    func testLegacyDisabledEnabledKeyMigratesToNeverHideOnlyWhenKeyExists() {
        let defaults = makeDefaults()
        defaults.set(false, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.enabled")
        defaults.set(0.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.neverHideDelay)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(store.nativeDockAutoHideDelay), 0)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.enabled"))
    }

    func testLegacyEnabledTrueWithZeroDelaySnapsToFiniteMinimum() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.enabled")
        defaults.set(0.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(store.nativeDockAutoHideDelay), 1)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.enabled"))
    }

    func testLegacyEnabledTrueWithSubMinimumDelaySnapsToFiniteMinimum() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.enabled")
        defaults.set(0.05, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(store.edgeAutoHideDelay), 1)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.enabled"))
    }

    func testSliderDelayMappingKeepsSubMinimumSecondsDistinctFromNeverHide() {
        XCTAssertEqual(AppSettingsStore.delayFromSliderIndex(0), AppSettingsStore.neverHideDelay)
        XCTAssertEqual(AppSettingsStore.delayFromSliderIndex(1), AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.delayFromSliderIndex(30), AppSettingsStore.finiteDelayMax)
        XCTAssertEqual(AppSettingsStore.delayFromSliderIndex(31), AppSettingsStore.neverWakeDelay)

        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(-99.0), 0)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(AppSettingsStore.neverHideDelay), 0)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(0.0), 1)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(0.3), 3)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(1.0), 10)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(3.0), 30)
        XCTAssertEqual(AppSettingsStore.sliderIndexFromDelay(AppSettingsStore.neverWakeDelay), 31)
    }

    func testSnapDelayClampsOnlySentinelBoundsToSpecialStates() {
        XCTAssertEqual(AppSettingsStore.snapDelay(-99.0), AppSettingsStore.neverHideDelay)
        XCTAssertEqual(AppSettingsStore.snapDelay(-0.2), AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.snapDelay(0.0), AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.snapDelay(0.05), AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.snapDelay(0.3), 0.3)
        XCTAssertEqual(AppSettingsStore.snapDelay(3.3), AppSettingsStore.finiteDelayMax)
        XCTAssertEqual(AppSettingsStore.snapDelay(999.0), AppSettingsStore.neverWakeDelay)
        XCTAssertEqual(AppSettingsStore.snapDelay(1.34), 1.3)
    }

    @MainActor
    func testDockPanelHeightDefaultsToNativeAndPersists() {
        let defaults = makeDefaults()
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight, .native)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight"), 30, "清洗后的值启动即写回")

        let store = AppSettingsStore(defaults: defaults)
        store.setDockPanelHeight(DockPanelHeight(clamping: 70))
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight.points, 48, "条高要跨重启保持")
        XCTAssertEqual(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight") as? Double, 48)
    }

    @MainActor
    func testDockPanelHeightRewritesCorruptStoredValueToNative() {
        let defaults = makeDefaults()
        defaults.set("huge", forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight, .native)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight"), 30)

        defaults.set(Double.nan, forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight, .native, "NaN 也要回退")

        defaults.set(999, forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight.points, DockPanelHeight.maximum, "越界夹到范围")
        XCTAssertEqual(
            defaults.double(forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight"),
            DockPanelHeight.maximum
        )
    }

    @MainActor
    func testLegacyDockSizeMigratesOnceAndIsNeverDeleted() {
        let defaults = makeDefaults()
        defaults.set("extraLarge", forKey: "io.github.kimchanhyung98.taskbar.dockSize")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight.points, 48)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight"), 48, "迁移结果写进新键")
        XCTAssertEqual(
            defaults.string(forKey: "io.github.kimchanhyung98.taskbar.dockSize"),
            "extraLarge",
            "旧键只读不删，回滚还读得回"
        )
    }

    @MainActor
    func testNewHeightKeyWinsOverLegacyTier() {
        let defaults = makeDefaults()
        defaults.set("small", forKey: "io.github.kimchanhyung98.taskbar.dockSize")
        defaults.set(37, forKey: "io.github.kimchanhyung98.taskbar.dockPanelHeight")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight.points, 37)
    }

    @MainActor
    func testUnknownLegacyTierFallsBackToNative() {
        let defaults = makeDefaults()
        defaults.set("gigantic", forKey: "io.github.kimchanhyung98.taskbar.dockSize")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).dockPanelHeight, .native)
        XCTAssertEqual(defaults.string(forKey: "io.github.kimchanhyung98.taskbar.dockSize"), "gigantic", "旧键不动")
    }

    @MainActor
    func testWindowLiftEnabledStaysOffForUpgradersAndPersists() {
        let defaults = makeDefaults()
        // 缺键即关是**拍板过的**，不是漏注册：最大化避让会真的改写别人应用的窗口尺寸，
        // 不能靠一次升级替老用户打开。全新安装那一次由 seed 方法显式写开（见下一条测试），
        // 别顺手把它「修」成 register: true——那会把所有老用户一并打开。
        XCTAssertFalse(AppSettingsStore(defaults: defaults).windowLiftEnabled, "升级上来的老用户维持关")

        let store = AppSettingsStore(defaults: defaults)
        store.setWindowLiftEnabled(true)
        XCTAssertTrue(store.windowLiftEnabled)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).windowLiftEnabled, "开启后要跨重启保持")

        store.setWindowLiftEnabled(false)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).windowLiftEnabled)
    }

    @MainActor
    func testFullscreenIntentDefaultsToOnAndPersists() {
        let defaults = makeDefaults()
        XCTAssertTrue(AppSettingsStore(defaults: defaults).fullscreenIntentEnabled)

        let store = AppSettingsStore(defaults: defaults)
        store.setFullscreenIntentEnabled(false)
        XCTAssertFalse(store.fullscreenIntentEnabled)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).fullscreenIntentEnabled)

        store.setFullscreenIntentEnabled(true)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).fullscreenIntentEnabled)
    }

    func testLegacyDockSizeRawValuesStayReadable() {
        XCTAssertEqual(
            ["small", "medium", "large", "extraLarge"].compactMap {
                DockPanelHeight.migratingLegacyTier(rawValue: $0)?.points
            },
            [46, 48, 48, 48]
        )
    }

    @MainActor
    func testNativeDockSliderCommandsCoverResidentFiniteAndNeverWake() {
        let resident = NativeDockPreferencesService.commands(for: AppSettingsStore.neverHideDelay)
        XCTAssertEqual(resident.count, 2)
        XCTAssertEqual(resident[0].executable, "/usr/bin/defaults")
        XCTAssertEqual(resident[0].arguments, ["write", "com.apple.dock", "autohide", "-bool", "false"])
        XCTAssertEqual(resident[1].arguments, ["Dock"])

        let finite = NativeDockPreferencesService.commands(for: 0.5)
        XCTAssertEqual(finite.count, 3)
        XCTAssertEqual(finite[0].arguments, ["write", "com.apple.dock", "autohide", "-bool", "true"])
        XCTAssertEqual(finite[1].arguments, ["write", "com.apple.dock", "autohide-delay", "-float", "0.5"])
        XCTAssertEqual(finite[2].arguments, ["Dock"])

        let neverWake = NativeDockPreferencesService.commands(for: AppSettingsStore.neverWakeDelay)
        XCTAssertEqual(neverWake[1].arguments, ["write", "com.apple.dock", "autohide-delay", "-float", "999.0"])
    }

    /// 引导那一屏的批量写入：**末尾只有一条 `killall Dock`**。每项各重启一次的话，
    /// 用户会看到屏幕连闪三下。
    @MainActor
    func testWelcomeRecommendationCommandsRestartDockExactlyOnce() {
        let all = NativeDockPreferencesService.commands(
            for: NativeDockRecommendations(
                autoHideDelay: AppSettingsStore.neverWakeDelay,
                minimizeEffectScale: true,
                minimizeIntoAppIcon: true
            )
        )
        XCTAssertEqual(all.count, 8)
        XCTAssertEqual(all[0].arguments, ["write", "com.apple.dock", "autohide", "-bool", "true"])
        XCTAssertEqual(all[1].arguments, ["write", "com.apple.dock", "autohide-delay", "-float", "999.0"])
        XCTAssertEqual(all[2].arguments, ["write", "com.apple.dock", "orientation", "-string", "bottom"])
        XCTAssertEqual(all[3].arguments, ["write", "com.apple.dock", "tilesize", "-int", "1"])
        XCTAssertEqual(all[4].arguments, ["write", "com.apple.dock", "magnification", "-bool", "false"])
        XCTAssertEqual(all[5].arguments, ["write", "com.apple.dock", "mineffect", "-string", "scale"])
        XCTAssertEqual(all[6].arguments, ["write", "com.apple.dock", "minimize-to-application", "-bool", "true"])
        XCTAssertEqual(all[7].executable, "/usr/bin/killall")
        XCTAssertEqual(all.filter { $0.executable == "/usr/bin/killall" }.count, 1)
    }

    /// 没勾「隐藏系统 Dock」时一个 autohide 键都不许写——不碰和写默认值不是一回事。
    @MainActor
    func testMinimizeOnlyRecommendationCommandsSkipAutohideKeys() {
        let minimizeOnly = NativeDockPreferencesService.commands(
            for: NativeDockRecommendations(
                autoHideDelay: nil,
                minimizeEffectScale: true,
                minimizeIntoAppIcon: true
            )
        )
        XCTAssertEqual(minimizeOnly.count, 3)
        XCTAssertFalse(minimizeOnly.contains { $0.arguments.contains("autohide") })
        XCTAssertFalse(minimizeOnly.contains { $0.arguments.contains("autohide-delay") })
        XCTAssertEqual(minimizeOnly.last?.executable, "/usr/bin/killall")
    }

    /// 一条都没勾：不写、不重启、不闪。
    @MainActor
    func testEmptyRecommendationCommandsAreNoOp() {
        XCTAssertTrue(
            NativeDockPreferencesService.commands(
                for: NativeDockRecommendations(
                    autoHideDelay: nil,
                    minimizeEffectScale: false,
                    minimizeIntoAppIcon: false
                )
            ).isEmpty
        )
    }

    @MainActor
    func testNativeDockPreferenceServiceDoesNotRunWhenSandboxed() async throws {
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            runner: { _, _ in XCTFail("샌드박스에서 명령을 실행함") },
            defaults: makeDefaults(),
            readDockValue: { _ in
                XCTFail("Sandboxed read")
                return nil
            },
            restoreDockValue: { _, _ in XCTFail("Sandboxed restore") }
        )

        XCTAssertFalse(service.isAvailable)
        do {
            try await service.apply(delay: 0.5)
            XCTFail("Dock 설정 쓰기가 실패해야 함")
        } catch NativeDockPreferencesError.sandboxed {}
    }

    @MainActor
    func testNativeDockSliderApplyStopsAtFirstFailedCommand() async throws {
        let commands = expectation(description: "실패한 쓰기까지 명령 두 번")
        commands.expectedFulfillmentCount = 2
        commands.assertForOverFulfill = true
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { executable, arguments in
                commands.fulfill()
                if arguments.contains("autohide-delay") {
                    throw NativeDockPreferencesError.commandFailed(executable: executable, status: 1)
                }
            },
            autohideReader: { nil },
            defaults: makeDefaults(),
            readDockValue: { _ in nil },
            restoreDockValue: { _, _ in XCTFail("Unexpected restore during apply") }
        )

        do {
            try await service.apply(delay: 0.5)
            XCTFail("Dock 설정 쓰기가 실패해야 함")
        } catch NativeDockPreferencesError.commandFailed {}
        await fulfillment(of: [commands], timeout: 1)
    }

    func testDockApplyAndRestoreKeepSystemIOOffMainThread() async throws {
        let defaults = makeDefaults()
        let restored = expectation(description: "Dock 원래 값 복원")
        func service(currentValue: Bool) -> NativeDockPreferencesService {
            NativeDockPreferencesService(
                sandbox: SandboxEnvironment(isSandboxed: false),
                runner: { _, _ in XCTAssertFalse(Thread.isMainThread) },
                defaults: defaults,
                readDockValue: { _ in
                    XCTAssertFalse(Thread.isMainThread)
                    return NSNumber(value: currentValue)
                },
                restoreDockValue: { key, original in
                    XCTAssertFalse(Thread.isMainThread)
                    XCTAssertEqual(key, "autohide")
                    XCTAssertEqual(original as? Bool, true)
                    restored.fulfill()
                }
            )
        }
        try await service(currentValue: true).apply(delay: AppSettingsStore.neverHideDelay)
        let preservedExternalValue = try await service(currentValue: false).restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalValue)
        await fulfillment(of: [restored], timeout: 1)
    }

    func testSlowDockCommandLeavesMainActorFreeAndQueuesReadUntilRestart() async throws {
        let started = expectation(description: "쓰기 시작")
        let release = DispatchSemaphore(value: 0)
        let restarted = DispatchGroup()
        restarted.enter()
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { executable, _ in
                if executable == "/usr/bin/killall" {
                    restarted.leave()
                } else {
                    started.fulfill()
                    // 메인 액터가 쓰기 도중 실행되어야 이 명령이 진행됨.
                    XCTAssertEqual(release.wait(timeout: .now() + 2), .success)
                }
            },
            autohideReader: {
                XCTAssertEqual(restarted.wait(timeout: .now()), .success)
                return NativeDockAutohideState(enabled: true, delay: nil)
            },
            defaults: makeDefaults()
        )
        let write = Task {
            try await service.apply(
                recommendations: .init(autoHideDelay: nil, minimizeEffectScale: true, minimizeIntoAppIcon: false)
            )
        }
        await fulfillment(of: [started], timeout: 1)
        // 현재 액터에서 조회를 제출하고 대기하는 동안 명령을 해제.
        Task { @MainActor in release.signal() }
        let state = await service.currentAutohideState()
        try await write.value
        XCTAssertEqual(state, NativeDockAutohideState(enabled: true, delay: nil))
    }

    func testNativeDockStateReadStopsBeforeValueAccessWhenSynchronizeFails() {
        var requestedKeys: [String] = []

        let state = NativeDockPreferencesService.readAutohideState(
            synchronize: { false },
            valueForKey: { key in
                requestedKeys.append(key)
                return nil
            }
        )

        XCTAssertNil(state)
        XCTAssertTrue(requestedKeys.isEmpty)
    }

    func testNativeDockStateDecoderDistinguishesMissingKeysFromCorruptValues() {
        XCTAssertEqual(
            NativeDockPreferencesService.decodeAutohideState(autohideValue: nil, delayValue: nil),
            NativeDockAutohideState(enabled: false, delay: nil)
        )
        XCTAssertEqual(
            NativeDockPreferencesService.decodeAutohideState(autohideValue: true, delayValue: 0.2),
            NativeDockAutohideState(enabled: true, delay: 0.2)
        )
        XCTAssertEqual(
            NativeDockPreferencesService.decodeAutohideState(autohideValue: nil, delayValue: 0.2),
            NativeDockAutohideState(enabled: false, delay: 0.2)
        )
        XCTAssertEqual(
            NativeDockPreferencesService.decodeAutohideState(autohideValue: false, delayValue: "bad"),
            NativeDockAutohideState(enabled: false, delay: nil),
            "系统明确关闭时，坏 delay 不得掩盖可信的 autohide 真值"
        )

        XCTAssertNil(NativeDockPreferencesService.decodeAutohideState(autohideValue: "true", delayValue: 0.2))
        XCTAssertNil(
            NativeDockPreferencesService.decodeAutohideState(autohideValue: NSNumber(value: 1), delayValue: 0.2)
        )
        XCTAssertNil(NativeDockPreferencesService.decodeAutohideState(autohideValue: true, delayValue: "0.2"))
        XCTAssertNil(NativeDockPreferencesService.decodeAutohideState(autohideValue: true, delayValue: false))
        XCTAssertNil(
            NativeDockPreferencesService.decodeAutohideState(
                autohideValue: true,
                delayValue: NSNumber(value: Double.nan)
            )
        )
        XCTAssertNil(
            NativeDockPreferencesService.decodeAutohideState(
                autohideValue: true,
                delayValue: NSNumber(value: Double.infinity)
            )
        )
    }

    func testLaunchAtLoginMenuPresentationCoversFourStates() {
        XCTAssertEqual(
            LaunchAtLoginMenuPresentation(state: .unsupported),
            LaunchAtLoginMenuPresentation(
                title: String(localized: "Open at Login (Unavailable)"),
                isEnabled: false,
                isChecked: false,
                showsSettingsItem: false
            )
        )
        XCTAssertEqual(
            LaunchAtLoginMenuPresentation(state: .off),
            LaunchAtLoginMenuPresentation(
                title: String(localized: "Open at Login"),
                isEnabled: true,
                isChecked: false,
                showsSettingsItem: false
            )
        )
        XCTAssertEqual(
            LaunchAtLoginMenuPresentation(state: .on),
            LaunchAtLoginMenuPresentation(
                title: String(localized: "Open at Login"),
                isEnabled: true,
                isChecked: true,
                showsSettingsItem: false
            )
        )
        XCTAssertEqual(
            LaunchAtLoginMenuPresentation(state: .requiresApproval),
            LaunchAtLoginMenuPresentation(
                title: String(localized: "Open at Login (Pending Approval)"),
                isEnabled: true,
                isChecked: false,
                showsSettingsItem: true
            )
        )
    }

    func testLaunchAtLoginMenuToggleDecisionCoversFourStates() {
        XCTAssertNil(LaunchAtLoginMenuModel.requestedEnabledValue(afterSelecting: .unsupported))
        XCTAssertEqual(LaunchAtLoginMenuModel.requestedEnabledValue(afterSelecting: .off), true)
        XCTAssertEqual(LaunchAtLoginMenuModel.requestedEnabledValue(afterSelecting: .on), false)
        XCTAssertEqual(LaunchAtLoginMenuModel.requestedEnabledValue(afterSelecting: .requiresApproval), true)
    }

    func testLaunchAtLoginColdStartPresentationUsesRealStatusOverStoredIntent() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: "io.github.kimchanhyung98.taskbar.launchAtLogin")
        let store = AppSettingsStore(defaults: defaults)

        let presentation = LaunchAtLoginMenuPresentation(state: .off)

        XCTAssertTrue(store.launchAtLogin)
        XCTAssertFalse(presentation.isChecked)
    }

    func testPanelVisibilityKeepsHiddenUntilAllReasonsAreCleared() {
        var state = PanelVisibilityState()

        state.setFullscreen(true)
        state.setEdgeAutoHidden(true)
        XCTAssertFalse(state.isVisible)

        state.setFullscreen(false)
        XCTAssertFalse(state.isVisible)

        state.setEdgeAutoHidden(false)
        XCTAssertTrue(state.isVisible)
    }

    func testPanelVisibilityInhibitorClearsEdgeAutoHideEvenAfterFullscreenExit() {
        var state = PanelVisibilityState()

        state.setEdgeAutoHidden(true)
        state.setFullscreen(true)
        state.setInhibitor(.dragging, active: true)
        state.setFullscreen(false)
        state.reconcileEdgeAutoHide(isEnabled: true)

        XCTAssertFalse(state.hideReasons.contains(.edgeAutoHide))
        XCTAssertTrue(state.isVisible)
    }

    func testPanelVisibilityConstantModeClearsEdgeAutoHide() {
        var state = PanelVisibilityState()

        state.setEdgeAutoHidden(true)
        state.reconcileEdgeAutoHide(isEnabled: false)

        XCTAssertTrue(state.isVisible)
    }

    /// Taskbar菜单（状态栏图标或任务条右键弹出的同一个）开着时，边缘自动隐藏必须停摆——
    /// 否则空闲计时照跑，任务条会从弹出的菜单底下缩掉。
    func testTaskbarMenuOpenInhibitsIdleHideAndReleasesOnClose() {
        var state = PanelVisibilityState()
        XCTAssertTrue(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.9))

        state.setInhibitor(.taskbarMenuOpen, active: true)
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.9))

        state.setInhibitor(.taskbarMenuOpen, active: false)
        XCTAssertTrue(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.9))
    }

    /// 菜单是在任务条已经缩起来的状态下弹的（用户从状态栏图标点开）：
    /// 抑制器要把它拉回来，不能让菜单孤零零地挂在没有任务条的地方。
    func testTaskbarMenuOpenClearsAnAlreadyHiddenEdgeAutoHide() {
        var state = PanelVisibilityState()
        state.setEdgeAutoHidden(true)
        XCTAssertFalse(state.isVisible)

        state.setInhibitor(.taskbarMenuOpen, active: true)
        state.reconcileEdgeAutoHide(isEnabled: true)

        XCTAssertTrue(state.isVisible)
    }

    func testEdgeAutoHideWakeRulesRequireHiddenFiniteDelayAndNoInhibitors() {
        var state = PanelVisibilityState()

        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmWake(state: state, delay: 0.9))

        state.setEdgeAutoHidden(true)
        XCTAssertTrue(EdgeAutoHideRuntimeRules.canArmWake(state: state, delay: 0.9))
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmWake(state: state, delay: AppSettingsStore.neverWakeDelay))
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmWake(state: state, delay: AppSettingsStore.neverHideDelay))

        state.setInhibitor(.startMenu, active: true)
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmWake(state: state, delay: 0.9))
    }

    func testEdgeAutoHideIdleRulesRequireVisibleAndNoInhibitors() {
        var state = PanelVisibilityState()

        XCTAssertTrue(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.9))
        XCTAssertEqual(EdgeAutoHideRuntimeRules.idleHideInterval(for: 0.9), EdgeAutoHideRuntimeRules.fixedIdleHideDelay)
        XCTAssertEqual(
            EdgeAutoHideRuntimeRules.idleHideInterval(for: AppSettingsStore.neverWakeDelay),
            EdgeAutoHideRuntimeRules.fixedIdleHideDelay
        )
        XCTAssertNil(EdgeAutoHideRuntimeRules.idleHideInterval(for: AppSettingsStore.neverHideDelay))

        state.setEdgeAutoHidden(true)
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.9))

        state.setEdgeAutoHidden(false)
        state.setInhibitor(.dragging, active: true)
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.9))
    }

    func testBottomHotZoneSuppressesIdleHideOnlyForFiniteWakeDelays() {
        XCTAssertTrue(EdgeAutoHideRuntimeRules.bottomHotZoneSuppressesIdleHide(delay: 0.1))
        XCTAssertTrue(EdgeAutoHideRuntimeRules.bottomHotZoneSuppressesIdleHide(delay: 0.9))
        XCTAssertTrue(EdgeAutoHideRuntimeRules.bottomHotZoneSuppressesIdleHide(delay: 3.0))

        // 999：自动隐藏但不唤醒——没有唤醒动作就没有"打架"风险，底边热区不该额外压住隐藏。
        XCTAssertFalse(EdgeAutoHideRuntimeRules.bottomHotZoneSuppressesIdleHide(delay: AppSettingsStore.neverWakeDelay))

        // -1：常驻显示——本来就不会隐藏，压不压都一样，规则仍应返回 false（不代表要生效）。
        XCTAssertFalse(EdgeAutoHideRuntimeRules.bottomHotZoneSuppressesIdleHide(delay: AppSettingsStore.neverHideDelay))
    }

    // MARK: - 常驻切换（toggleEdgeAutoHideMode）与 remembered 播种

    func testToggleFromFiniteDelayEntersResidentAndRestoresSameDelay() {
        let defaults = makeDefaults()
        defaults.set(0.5, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")
        let store = AppSettingsStore(defaults: defaults)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.neverHideDelay)
        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, 0.5)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, 0.5)
    }

    func testToggleFromNeverWakeRoundTripsBackToNeverWake() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        store.setEdgeAutoHideDelay(AppSettingsStore.neverWakeDelay)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.neverHideDelay)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.neverWakeDelay)
    }

    func testToggleFromResidentWithoutHistoryFallsBackToDefaultDelay() {
        let defaults = makeDefaults()
        defaults.set(AppSettingsStore.neverHideDelay, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")
        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)
    }

    func testRememberedSeedsFromCurrentFiniteValueOverStaleStoredValue() {
        let defaults = makeDefaults()
        defaults.set(0.5, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")
        defaults.set(2.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.lastEnabledDelay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, 0.5)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.lastEnabledDelay"), 0.5)
    }

    func testRememberedIsReadOnlyWhenCurrentIsResident() {
        let defaults = makeDefaults()
        defaults.set(AppSettingsStore.neverHideDelay, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")
        defaults.set(2.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.lastEnabledDelay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, 2.0)
    }

    func testCorruptRememberedValuesFallBackToDefault() {
        let corruptValues: [Any] = ["字符串", Double.nan, AppSettingsStore.neverHideDelay, -50.0]
        for corrupt in corruptValues {
            let defaults = makeDefaults()
            defaults.set(
                AppSettingsStore.neverHideDelay,
                forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay"
            )
            defaults.set(corrupt, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.lastEnabledDelay")

            let store = AppSettingsStore(defaults: defaults)

            XCTAssertEqual(
                store.lastEnabledEdgeAutoHideDelay,
                AppSettingsStore.defaultEnabledEdgeAutoHideDelay,
                "corrupt=\(corrupt)"
            )
        }
    }

    func testLegacyDisabledMigrationThenToggleRestoresDefaultDelay() {
        let defaults = makeDefaults()
        defaults.set(false, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.enabled")
        defaults.set(0.7, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")

        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.neverHideDelay)
        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)

        store.toggleEdgeAutoHideMode()
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)
    }

    func testCrossStoreRebuildKeepsRememberedDelay() {
        let defaults = makeDefaults()
        let first = AppSettingsStore(defaults: defaults)
        first.setEdgeAutoHideDelay(2.0)
        first.toggleEdgeAutoHideMode()
        XCTAssertEqual(first.edgeAutoHideDelay, AppSettingsStore.neverHideDelay)

        let second = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(second.edgeAutoHideDelay, AppSettingsStore.neverHideDelay)
        XCTAssertEqual(second.lastEnabledEdgeAutoHideDelay, 2.0)

        second.toggleEdgeAutoHideMode()
        XCTAssertEqual(second.edgeAutoHideDelay, 2.0)
    }

    func testNonFiniteSetterInputsAreIgnored() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        store.setEdgeAutoHideDelay(0.5)

        store.setEdgeAutoHideDelay(.nan)
        store.setEdgeAutoHideDelay(.infinity)
        store.setEdgeAutoHideDelay(-.infinity)
        store.setNativeDockAutoHideDelay(.nan)

        XCTAssertEqual(store.edgeAutoHideDelay, 0.5)
        XCTAssertEqual(store.lastEnabledEdgeAutoHideDelay, 0.5)
        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.defaultNativeDockAutoHideDelay)
    }

    func testSnapDelayReturnsFallbackForNonFiniteInput() {
        XCTAssertEqual(AppSettingsStore.snapDelay(.nan), AppSettingsStore.defaultEnabledEdgeAutoHideDelay)
        XCTAssertEqual(AppSettingsStore.snapDelay(.infinity, fallbackForNonFinite: 1.0), 1.0)
        XCTAssertEqual(AppSettingsStore.snapDelay(-.infinity, fallbackForNonFinite: 2.0), 2.0)
    }

    func testStoredActiveDelayRejectsWrongTypesAndUsesPerGroupFallback() {
        XCTAssertEqual(AppSettingsStore.sanitizedStoredDelay("bad", fallback: 1.0), 1.0)
        XCTAssertEqual(AppSettingsStore.sanitizedStoredDelay(true, fallback: 1.0), 1.0)
        XCTAssertEqual(AppSettingsStore.sanitizedStoredDelay(NSNumber(value: Double.nan), fallback: 1.0), 1.0)
        XCTAssertEqual(AppSettingsStore.sanitizedStoredDelay(2.04, fallback: 1.0), 2.0)

        let defaults = makeDefaults()
        defaults.set("bad", forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")
        defaults.set(true, forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.defaultNativeDockAutoHideDelay)
        XCTAssertEqual(store.edgeAutoHideDelay, AppSettingsStore.defaultEnabledEdgeAutoHideDelay)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay"), 1.0)
        XCTAssertEqual(defaults.double(forKey: "io.github.kimchanhyung98.taskbar.autoHide.edge.delay"), 0.1)
    }

    func testSanitizedLastEnabledDelayNeverReturnsResident() {
        XCTAssertEqual(
            AppSettingsStore.sanitizedLastEnabledDelay(nil),
            AppSettingsStore.defaultEnabledEdgeAutoHideDelay
        )
        XCTAssertEqual(
            AppSettingsStore.sanitizedLastEnabledDelay(.nan),
            AppSettingsStore.defaultEnabledEdgeAutoHideDelay
        )
        XCTAssertEqual(
            AppSettingsStore.sanitizedLastEnabledDelay(AppSettingsStore.neverHideDelay),
            AppSettingsStore.defaultEnabledEdgeAutoHideDelay
        )
        XCTAssertEqual(
            AppSettingsStore.sanitizedLastEnabledDelay(-50.0),
            AppSettingsStore.defaultEnabledEdgeAutoHideDelay
        )
        XCTAssertEqual(AppSettingsStore.sanitizedLastEnabledDelay(0.05), AppSettingsStore.finiteDelayMin)
        XCTAssertEqual(AppSettingsStore.sanitizedLastEnabledDelay(2.0), 2.0)
        XCTAssertEqual(
            AppSettingsStore.sanitizedLastEnabledDelay(AppSettingsStore.neverWakeDelay),
            AppSettingsStore.neverWakeDelay
        )
    }

    // MARK: - 反转鼠标滚轮

    func testAppearanceDefaultsToSystemAndRoundTrips() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.appearanceMode, .system)
        XCTAssertNil(
            defaults.object(forKey: "io.github.kimchanhyung98.taskbar.appearance"),
            "reading must not write the default back"
        )

        store.setAppearanceMode(.dark)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).appearanceMode, .dark)
        store.setAppearanceMode(.light)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).appearanceMode, .light)
    }

    func testAppearanceFallsBackToSystemOnABadValueAndIgnoresTheOrphanKey() {
        let defaults = makeDefaults()
        defaults.set("midnight", forKey: "io.github.kimchanhyung98.taskbar.appearance")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).appearanceMode, .system)

        // The pre-glass key is an orphan: a choice stored there must not come back.
        let orphaned = makeDefaults()
        orphaned.set("dark", forKey: "io.github.kimchanhyung98.taskbar.appearanceMode")
        XCTAssertEqual(AppSettingsStore(defaults: orphaned).appearanceMode, .system)
        XCTAssertEqual(orphaned.string(forKey: "io.github.kimchanhyung98.taskbar.appearanceMode"), "dark")
    }

    // MARK: - 自定义显隐快捷键存储

    func testEdgeToggleShortcutDefaultsToNilAndRoundTrips() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertNil(store.edgeToggleShortcut, "缺键 = 默认 ⌥⇧⌘D")

        let custom = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: 4352, glyphs: "⌃⌘K")
        store.setEdgeToggleShortcut(custom)
        XCTAssertEqual(store.edgeToggleShortcut, custom)

        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.edgeToggleShortcut, custom, "跨启动往返")
    }

    func testStartMenuShortcutStartsUnsetAndPersistsOnlyUntilRemoved() {
        let defaults = makeDefaults()
        let key = "io.github.kimchanhyung98.taskbar.hotKey.startMenu"
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertNil(store.startMenuShortcut)
        XCTAssertNil(defaults.object(forKey: key))

        let custom = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: 4352, glyphs: "⌃⌘K")
        store.setStartMenuShortcut(custom)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).startMenuShortcut, custom)
        XCTAssertNil(store.edgeToggleShortcut)

        store.setStartMenuShortcut(nil)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertNil(AppSettingsStore(defaults: defaults).startMenuShortcut)

        defaults.set(["keyCode": 99999, "modifiers": 4352, "glyphs": "⌃⌘K"], forKey: key)
        XCTAssertNil(AppSettingsStore(defaults: defaults).startMenuShortcut)
    }

    func testStoredShortcutsRejectModifiersOutsideUInt32WithoutChangingStoredData() {
        let defaults = makeDefaults()
        for key in ["hotKey.edgeAutoHideMode", "hotKey.startMenu"] {
            let storageKey = "io.github.kimchanhyung98.taskbar." + key
            for modifiers in [-1, Int(UInt32.max) + 1, Int.max] {
                defaults.set(["keyCode": 40, "modifiers": modifiers, "glyphs": "⌃⌘K"], forKey: storageKey)
                let store = AppSettingsStore(defaults: defaults)
                XCTAssertNil(key == "hotKey.startMenu" ? store.startMenuShortcut : store.edgeToggleShortcut)
                XCTAssertEqual(defaults.dictionary(forKey: storageKey)?["modifiers"] as? Int, modifiers)
            }
            defaults.removeObject(forKey: storageKey)
        }
    }

    func testEdgeToggleShortcutResetRemovesKeyAndMalformedFallsBackToNil() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        store.setEdgeToggleShortcut(StoredHotKeyShortcut(keyCode: 40, carbonModifiers: 4352, glyphs: "⌃⌘K"))

        store.setEdgeToggleShortcut(nil)
        XCTAssertNil(store.edgeToggleShortcut)
        XCTAssertNil(
            defaults.dictionary(forKey: "io.github.kimchanhyung98.taskbar.hotKey.edgeAutoHideMode"),
            "恢复默认要删键，不是写空值"
        )

        // 坏数据（类型不对 / 字段缺失 / 超范围）一律回落 nil，不能让启动读入炸掉或存半个键。
        defaults.set(
            ["keyCode": "not-a-number", "glyphs": "X"],
            forKey: "io.github.kimchanhyung98.taskbar.hotKey.edgeAutoHideMode"
        )
        XCTAssertNil(AppSettingsStore(defaults: defaults).edgeToggleShortcut)
        defaults.set(
            ["keyCode": 99999, "modifiers": 256, "glyphs": "X"],
            forKey: "io.github.kimchanhyung98.taskbar.hotKey.edgeAutoHideMode"
        )
        XCTAssertNil(AppSettingsStore(defaults: defaults).edgeToggleShortcut, "keyCode 超出 16 位不认")
        defaults.set(
            ["keyCode": 40, "modifiers": 256, "glyphs": ""],
            forKey: "io.github.kimchanhyung98.taskbar.hotKey.edgeAutoHideMode"
        )
        XCTAssertNil(AppSettingsStore(defaults: defaults).edgeToggleShortcut, "空字形不认")
    }

    // MARK: - 菜单分组标题纯逻辑

    /// 快捷键只在 Carbon 注册成功时才写进标题——注册失败时按不出来，提了就是骗人。
    /// 2026-08-24 起字形由调用方传入（用户可改键），标题跟着当前生效的组合走。
    func testEdgeSectionTitleMentionsShortcutOnlyWhenRegistered() {
        XCTAssertEqual(
            AutoHideToggleMenuModel.edgeSectionTitle(isHotKeyRegistered: true, glyphs: "⌥⇧⌘D"),
            String(format: String(localized: "Taskbar (%@ to show/hide)"), "⌥⇧⌘D")
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.edgeSectionTitle(isHotKeyRegistered: true, glyphs: "⌃⌘K"),
            String(format: String(localized: "Taskbar (%@ to show/hide)"), "⌃⌘K")
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.edgeSectionTitle(isHotKeyRegistered: false, glyphs: "⌃⌘K"),
            String(localized: "Taskbar app name", defaultValue: "Taskbar"),
            "注册失败时不提任何组合"
        )
    }

    func testNativeApplyRowAppearsOnlyWhenDraftDiffersFromAppliedTier() {
        // 同一档位（含浮点表示误差）不该浮出确认行：没有要应用的东西。
        XCTAssertFalse(AutoHideToggleMenuModel.shouldShowNativeApply(draft: 1.0, applied: 1.0))
        XCTAssertFalse(
            AutoHideToggleMenuModel.shouldShowNativeApply(
                draft: AppSettingsStore.neverHideDelay,
                applied: AppSettingsStore.neverHideDelay
            )
        )
        // 比的是整数档位而非浮点：滑块只能停在档位上，档间的值归到同一档就是「没变」。
        XCTAssertFalse(AutoHideToggleMenuModel.shouldShowNativeApply(draft: 1.0 + 1e-12, applied: 1.0))

        XCTAssertTrue(
            AutoHideToggleMenuModel.shouldShowNativeApply(
                draft: AppSettingsStore.neverWakeDelay,
                applied: AppSettingsStore.neverHideDelay
            )
        )
        XCTAssertTrue(AutoHideToggleMenuModel.shouldShowNativeApply(draft: 0.5, applied: 1.0))
    }

    func testNativeApplyTitleNamesTheTargetTier() {
        XCTAssertEqual(
            AutoHideToggleMenuModel.nativeApplyTitle(draft: AppSettingsStore.neverWakeDelay),
            String(format: String(localized: "Apply “%@” (the Dock will restart)"), String(localized: "Never Wake"))
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.nativeApplyTitle(draft: AppSettingsStore.neverHideDelay),
            String(format: String(localized: "Apply “%@” (the Dock will restart)"), String(localized: "Always Visible"))
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.nativeApplyTitle(draft: 1.0),
            String(format: String(localized: "Apply “%@” (the Dock will restart)"), "1.0s")
        )
    }

    func testDelayDisplayNameIsSharedBySliderAndApplyRow() {
        // 滑块本体与确认行必须同一口径，否则确认行说的档位和滑块显示的不是一回事。
        XCTAssertEqual(AutoHideToggleMenuModel.delayDisplayName(sliderIndex: 0), String(localized: "Always Visible"))
        XCTAssertEqual(
            AutoHideToggleMenuModel.delayDisplayName(sliderIndex: AppSettingsStore.sliderIndexMax),
            String(localized: "Never Wake")
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.delayDisplayName(
                sliderIndex: AppSettingsStore.sliderIndexFromDelay(1.0)
            ),
            "1.0s"
        )
    }

    func testResolvedStoreDelayCoversWriteAndReadQuadrants() {
        let target = 0.5
        let previous = AppSettingsStore.neverHideDelay

        // 系统可读 → 一律以系统真值为准，与写入是否成功无关。
        XCTAssertEqual(
            AutoHideToggleMenuModel.resolvedStoreDelay(
                writeSucceeded: true,
                systemState: NativeDockAutohideState(enabled: true, delay: 0.5),
                target: target,
                previous: previous
            ),
            0.5
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.resolvedStoreDelay(
                writeSucceeded: false,
                systemState: NativeDockAutohideState(enabled: true, delay: 0.5),
                target: target,
                previous: previous
            ),
            0.5,
            "多步写入可能已部分生效，读得到就按读到的来"
        )
        // 写成功但读不回来 → 保留 target。回滚会让 UI 和已经生效的系统设置相反。
        XCTAssertEqual(
            AutoHideToggleMenuModel.resolvedStoreDelay(
                writeSucceeded: true,
                systemState: nil,
                target: target,
                previous: previous
            ),
            target
        )
        // 写失败又读不回来 → 只能整体退回改动前。
        XCTAssertEqual(
            AutoHideToggleMenuModel.resolvedStoreDelay(
                writeSucceeded: false,
                systemState: nil,
                target: target,
                previous: previous
            ),
            previous
        )
    }

    func testNativeDockSectionTitleMentionsSystemShortcutAsPlainText() {
        // ⌥⌘D 归 macOS，我们不定义也不注册它。删掉显隐命令后它是「把 Dock 临时叫回来」的
        // 唯一一键入口，所以标题必须提到它——但只能是纯文字，设成 keyEquivalent 会被菜单捕获。
        XCTAssertTrue(AutoHideToggleMenuModel.nativeDockSectionTitle.contains("⌥⌘D"))
        // 「Dock」两种语言里都在（中文「系统 Dock」/ 英文「The Dock」），断言语言无关的那部分。
        XCTAssertTrue(AutoHideToggleMenuModel.nativeDockSectionTitle.contains("Dock"))
    }

    func testReconciledStoreDelayAlignsStoreWithSystemTruth() {
        // 系统关着：存值不是常驻就改成常驻；已是常驻则无需改动。
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: false,
                systemDelay: nil,
                currentStoreDelay: 1.0
            ),
            AppSettingsStore.neverHideDelay
        )
        XCTAssertNil(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: false,
                systemDelay: 0.5,
                currentStoreDelay: AppSettingsStore.neverHideDelay
            )
        )

        // 系统开着：对齐到系统延迟（吸附到合法档位）；键不存在用系统默认 0.5。
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: true,
                systemDelay: 0.2,
                currentStoreDelay: AppSettingsStore.neverHideDelay
            ),
            0.2
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: true,
                systemDelay: nil,
                currentStoreDelay: AppSettingsStore.neverHideDelay
            ),
            AutoHideToggleMenuModel.systemDefaultAutohideDelay
        )
        // 999（不唤醒档）原样往返；0 吸附到最小档 0.1；已一致返回 nil。
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: true,
                systemDelay: 999.0,
                currentStoreDelay: 1.0
            ),
            AppSettingsStore.neverWakeDelay
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(systemEnabled: true, systemDelay: 0.0, currentStoreDelay: 1.0),
            AppSettingsStore.finiteDelayMin
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: true,
                systemDelay: -1.0,
                currentStoreDelay: 1.0
            ),
            AppSettingsStore.finiteDelayMin,
            "系统开关明确开启时，负 delay 不能被解释成 App 的常驻哨兵"
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.reconciledStoreDelay(
                systemEnabled: true,
                systemDelay: .nan,
                currentStoreDelay: 0.2
            ),
            AppSettingsStore.defaultNativeDockAutoHideDelay
        )
        XCTAssertNil(
            AutoHideToggleMenuModel.reconciledStoreDelay(systemEnabled: true, systemDelay: 1.0, currentStoreDelay: 1.0)
        )
    }

    @MainActor
    func testNativeDockAutohideStateReadRespectsSandboxAndInjectedReader() async {
        let sandboxed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            runner: { _, _ in },
            autohideReader: { NativeDockAutohideState(enabled: true, delay: 0.5) }
        )
        let sandboxedState = await sandboxed.currentAutohideState()
        XCTAssertNil(sandboxedState, "沙箱下读不到，返回 nil 让调用方回退存值")

        let readable = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in },
            autohideReader: { NativeDockAutohideState(enabled: true, delay: 0.2) }
        )
        let readableState = await readable.currentAutohideState()
        XCTAssertEqual(readableState, NativeDockAutohideState(enabled: true, delay: 0.2))
    }

    @MainActor
    func testSystemTruthReadersRunOffMainThread() async {
        let launch = LaunchAtLoginService(backend: ThreadProbeLaunchBackend())
        let launchState = await launch.currentState()
        XCTAssertEqual(launchState, .on)

        let native = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in },
            autohideReader: {
                NativeDockAutohideState(enabled: !Thread.isMainThread, delay: 0.4)
            }
        )
        let nativeState = await native.currentAutohideState()
        XCTAssertEqual(
            nativeState,
            NativeDockAutohideState(enabled: true, delay: 0.4)
        )
    }

    func testOpenSystemDockSettingsUsesDeepLinkFirst() {
        var openedURLs: [URL] = []
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in },
            autohideReader: { nil },
            urlOpener: { url in
                openedURLs.append(url)
                return true
            }
        )

        XCTAssertTrue(service.openSystemSettings())
        XCTAssertEqual(openedURLs.map(\.absoluteString), ["x-apple.systempreferences:com.apple.preference.dock"])
    }

    func testOpenSystemDockSettingsFallsBackToPreferencePane() {
        var openedURLs: [URL] = []
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in },
            autohideReader: { nil },
            urlOpener: { url in
                openedURLs.append(url)
                return url.isFileURL
            }
        )

        XCTAssertTrue(service.openSystemSettings())
        XCTAssertEqual(openedURLs.count, 2)
        XCTAssertEqual(openedURLs[0].absoluteString, "x-apple.systempreferences:com.apple.preference.dock")
        XCTAssertEqual(openedURLs[1].path, "/System/Library/PreferencePanes/Dock.prefPane")
    }

    func testOpenSystemDockSettingsReportsFailureAfterBothAttempts() {
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in },
            autohideReader: { nil },
            urlOpener: { _ in false }
        )

        XCTAssertFalse(service.openSystemSettings())
    }

    func testOpenSystemDockSettingsIsNotBlockedBySandboxWriteGate() {
        var openedURLs: [URL] = []
        let service = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            runner: { _, _ in },
            autohideReader: { nil },
            urlOpener: { url in
                openedURLs.append(url)
                return true
            }
        )

        XCTAssertFalse(service.isAvailable)
        XCTAssertTrue(service.openSystemSettings())
        XCTAssertEqual(openedURLs.count, 1)
    }

    // MARK: - 系统 Dock 组 remembered 镜像

    func testNativeRememberedSeedsFromCurrentFiniteValueOverStaleStoredValue() {
        let defaults = makeDefaults()
        defaults.set(2.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay")
        defaults.set(0.5, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.lastEnabledDelay")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.lastEnabledNativeDockAutoHideDelay, 2.0)
        XCTAssertEqual(
            defaults.double(forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.lastEnabledDelay"),
            2.0
        )
    }

    func testNativeRememberedIsReadWhenCurrentIsResidentAndCorruptFallsBackToNativeDefault() {
        let defaults = makeDefaults()
        defaults.set(
            AppSettingsStore.neverHideDelay,
            forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay"
        )
        defaults.set(2.0, forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.lastEnabledDelay")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).lastEnabledNativeDockAutoHideDelay, 2.0)

        let corrupted = makeDefaults()
        corrupted.set(
            AppSettingsStore.neverHideDelay,
            forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay"
        )
        corrupted.set(
            AppSettingsStore.neverHideDelay,
            forKey: "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.lastEnabledDelay"
        )
        // 回退值是 native 组自己的默认档位 1.0，不是 edge 的 0.1。
        XCTAssertEqual(
            AppSettingsStore(defaults: corrupted).lastEnabledNativeDockAutoHideDelay,
            AppSettingsStore.defaultNativeDockAutoHideDelay
        )
    }

    func testNativeSetterSyncsRememberedBeforeActiveDedup() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)

        store.setNativeDockAutoHideDelay(2.0)
        XCTAssertEqual(store.lastEnabledNativeDockAutoHideDelay, 2.0)

        store.setNativeDockAutoHideDelay(AppSettingsStore.neverHideDelay)
        XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.neverHideDelay)
        XCTAssertEqual(store.lastEnabledNativeDockAutoHideDelay, 2.0, "写入常驻不动 remembered")

        let rebuilt = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(rebuilt.lastEnabledNativeDockAutoHideDelay, 2.0, "跨 Store 重建保留 remembered")
    }

    func testSanitizedLastEnabledDelayHonorsPerGroupFallback() {
        XCTAssertEqual(
            AppSettingsStore.sanitizedLastEnabledDelay(nil, fallback: AppSettingsStore.defaultNativeDockAutoHideDelay),
            1.0
        )
        XCTAssertEqual(AppSettingsStore.sanitizedLastEnabledDelay(.nan, fallback: 1.0), 1.0)
        XCTAssertEqual(AppSettingsStore.sanitizedLastEnabledDelay(AppSettingsStore.neverHideDelay, fallback: 1.0), 1.0)
        XCTAssertEqual(AppSettingsStore.sanitizedLastEnabledDelay(2.0, fallback: 1.0), 2.0)
    }

    func testFullscreenPendingConfirmationIsAtomicAndStaleTimeoutCannotRevealPanels() {
        var state = PanelVisibilityState()
        state.beginFullscreenTransition(generation: 7)
        XCTAssertFalse(state.isVisible)
        XCTAssertTrue(state.isHiddenForFullscreen)
        XCTAssertFalse(state.timeoutFullscreenTransition(generation: 6))
        XCTAssertFalse(state.isVisible)

        XCTAssertTrue(state.confirmFullscreenTransition(generation: 7))
        XCTAssertFalse(state.isVisible)
        XCTAssertNil(state.fullscreenTransitionGeneration)
        XCTAssertTrue(state.isHiddenForFullscreen)
        XCTAssertFalse(state.hideReasons.contains(.fullscreenTransitionPending))
        XCTAssertTrue(state.hideReasons.contains(.fullscreen))
    }

    func testFullscreenPendingTimeoutPreservesEdgeHiddenStateAndBlocksEdgeTimers() {
        var state = PanelVisibilityState()
        state.setEdgeAutoHidden(true)
        state.beginFullscreenTransition(generation: 8)
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmWake(state: state, delay: 0.5))
        XCTAssertFalse(EdgeAutoHideRuntimeRules.canArmIdleHide(state: state, delay: 0.5))

        XCTAssertTrue(state.timeoutFullscreenTransition(generation: 8))
        XCTAssertFalse(state.isVisible)
        XCTAssertFalse(state.isHiddenForFullscreen)
        XCTAssertTrue(state.hideReasons.contains(.edgeAutoHide))
    }

    func testFullscreenSpaceHoldBeginsOnlyFromConfirmedFullscreen() {
        XCTAssertTrue(FullscreenSpaceHoldDecision.shouldBegin(isFullscreen: true, hasInputIntent: false))
        XCTAssertFalse(FullscreenSpaceHoldDecision.shouldBegin(isFullscreen: false, hasInputIntent: false))
        XCTAssertFalse(FullscreenSpaceHoldDecision.shouldBegin(isFullscreen: true, hasInputIntent: true))
    }

    // 保持存续期间，**两个方向的瞬时裁决都不放行**。2026-08-30 前 true 是直接 .apply 的，
    // 结果退全屏瞬间 CG 滞后报出的假 true 销毁了 120ms 保持、正确的 AX false 被 .stale 丢弃，
    // 条要等 5 秒对账才回归（实测指纹见 Docs/05）。true 在保持期间本就无事可做——状态已是
    // .fullscreen；一切等终审。
    func testFullscreenSpaceHoldSuppressesTransientVerdictsInBothDirections() {
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: 4,
                activeGeneration: 4,
                isFinalWindowedConfirmation: false
            ),
            .hold
        )
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: true,
                expectedGeneration: 4,
                activeGeneration: 4,
                isFinalWindowedConfirmation: false
            ),
            .hold
        )
    }

    // 退全屏的完整剧本回归：空间切换臂起保持 → 过渡期 CG 假 true 不得灭保持 →
    // 终审 false 放行揭示；终审 true（真·全→全切换）同样放行、维持隐藏。
    func testFullscreenSpaceHoldExitScenarioRevealsOnFinalVerdictOnly() {
        let g: UInt64 = 9
        // 过渡期 space-cg true：保持
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: true,
                expectedGeneration: g,
                activeGeneration: g,
                isFinalWindowedConfirmation: false
            ),
            .hold
        )
        // 随后的 space-ax false（同代号，非终审）：仍保持
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: g,
                activeGeneration: g,
                isFinalWindowedConfirmation: false
            ),
            .hold
        )
        // 120ms 终审 false：放行 → 揭示
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: g,
                activeGeneration: g,
                isFinalWindowedConfirmation: true
            ),
            .apply
        )
        // 120ms 终审 true（全→全）：也放行 → 维持隐藏
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: true,
                expectedGeneration: g,
                activeGeneration: g,
                isFinalWindowedConfirmation: true
            ),
            .apply
        )
    }

    func testFullscreenSpaceHoldRequiresFinalConfirmationBeforeWindowedReveal() {
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: 7,
                activeGeneration: 7,
                isFinalWindowedConfirmation: true
            ),
            .apply
        )
        XCTAssertEqual(FullscreenSpaceHoldDecision.postSpaceConfirmationDelay, 0.12)
        XCTAssertEqual(FullscreenSpaceHoldDecision.activationFallbackDelay, 0.5)
    }

    func testFullscreenSpaceHoldRejectsOldGenerationAndAppliesWithoutHold() {
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: 8,
                activeGeneration: 9,
                isFinalWindowedConfirmation: true
            ),
            .stale
        )
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: 9,
                activeGeneration: nil,
                isFinalWindowedConfirmation: true
            ),
            .stale
        )
        XCTAssertEqual(
            FullscreenSpaceHoldDecision.disposition(
                isFullscreenVerdict: false,
                expectedGeneration: nil,
                activeGeneration: nil,
                isFinalWindowedConfirmation: false
            ),
            .apply
        )
    }

    func testTaskbarScreenPlacementDefaultsToFollowMouseWithoutWritingKeys() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.taskbarScreenPlacement, .followMouse)
        XCTAssertEqual(store.displayButtonScope, .allDisplays)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.buttonScope"))
        // 缺键即默认，init 不许把键写出来（老用户升级无感）。
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"))
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned"))
    }

    func testTaskbarScreenPlacementPinnedRoundTrips() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        let selection = PinnedScreenSelection(uuid: "UUID-1", name: "LG HDR 4K")

        store.setTaskbarScreenPlacement(.pinned(selection))

        XCTAssertEqual(store.taskbarScreenPlacement, .pinned(selection))
        let rebuilt = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(rebuilt.taskbarScreenPlacement, .pinned(selection))
    }

    func testTaskbarScreenPlacementPinnedWithBrokenSelectionFallsBackAndRewritesMode() {
        let defaults = makeDefaults()
        defaults.set("pinned", forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode")
        defaults.set(["uuid": 42], forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.taskbarScreenPlacement, .followMouse)
        XCTAssertEqual(
            defaults.string(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"),
            "followMouse",
            "坏选择回退后要立刻重写 mode 键，否则每次启动重走回退且 UI 与存值对不上"
        )
    }

    func testTaskbarScreenPlacementUnknownModeDegradesWithoutRewritingKey() {
        let defaults = makeDefaults()
        defaults.set("someFutureMode", forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode")

        let store = AppSettingsStore(defaults: defaults)

        XCTAssertEqual(store.taskbarScreenPlacement, .followMouse)
        XCTAssertEqual(
            defaults.string(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"),
            "someFutureMode",
            "将来版本的档被老版本读到时只降级运行，不毁掉用户的选择"
        )
    }

    func testTaskbarScreenPlacementAllScreensRoundTrips() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)

        store.setTaskbarScreenPlacement(.allScreens)

        XCTAssertEqual(store.taskbarScreenPlacement, .allScreens)
        XCTAssertEqual(defaults.string(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"), "allScreens")
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarScreenPlacement, .allScreens)

        store.setDisplayButtonScope(.mainAndOwningDisplay)
        store.setTaskbarScreenPlacement(.mainDisplay)
        let reopened = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reopened.taskbarScreenPlacement, .mainDisplay)
        reopened.setTaskbarScreenPlacement(.allScreens)
        XCTAssertEqual(reopened.displayButtonScope, .mainAndOwningDisplay)
    }

    func testLegacyPerDisplayModePreservesWindowFilteringAfterSwitchingAndRelaunching() {
        let defaults = makeDefaults()
        defaults.set("allScreensPerDisplay", forKey: TaskbarIdentity.releaseID + ".taskbarScreen.mode")

        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.taskbarScreenPlacement, .allScreens)
        XCTAssertEqual(store.displayButtonScope, .owningDisplay)
        store.setTaskbarScreenPlacement(.mainDisplay)
        let reopened = AppSettingsStore(defaults: defaults)
        reopened.setTaskbarScreenPlacement(.allScreens)
        XCTAssertEqual(reopened.displayButtonScope, .owningDisplay)
        reopened.selectTaskbarScreen(token: "allScreensMainAndOwning", screens: [])
        XCTAssertEqual(reopened.displayButtonScope, .mainAndOwningDisplay)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).displayButtonScope, .mainAndOwningDisplay)
    }

    func testSelectingMainDisplayPersistsModeAndPreservesLastPinnedScreen() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        let screens = [(uuid: "A", title: "Built-in"), (uuid: "B", title: "External")]
        store.selectTaskbarScreen(token: "screen:B", screens: screens)
        store.selectTaskbarScreen(token: "mainDisplay", screens: screens)

        XCTAssertEqual(store.taskbarScreenPlacement, .mainDisplay)
        XCTAssertEqual(defaults.string(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"), "mainDisplay")
        XCTAssertEqual(
            defaults.dictionary(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned") as? [String: String],
            ["uuid": "B", "name": "External"]
        )
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarScreenPlacement, .mainDisplay)
    }

    func testLegacyPerDisplayMigrationPreservesAnExistingButtonScope() {
        for scope in TaskbarDisplayButtonScope.allCases {
            let defaults = makeDefaults()
            defaults.set("allScreensPerDisplay", forKey: TaskbarIdentity.releaseID + ".taskbarScreen.mode")
            defaults.set(scope.rawValue, forKey: TaskbarIdentity.releaseID + ".taskbarScreen.buttonScope")

            let store = AppSettingsStore(defaults: defaults)

            XCTAssertEqual(store.taskbarScreenPlacement, .allScreens)
            XCTAssertEqual(store.displayButtonScope, scope)
            XCTAssertEqual(defaults.string(forKey: TaskbarIdentity.releaseID + ".taskbarScreen.mode"), "allScreens")
            XCTAssertEqual(AppSettingsStore(defaults: defaults).displayButtonScope, scope)
        }
    }

    func testTaskbarScreenPlacementAllScreensKeepsPinnedSelectionRemembered() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        let selection = PinnedScreenSelection(uuid: "UUID-1", name: "LG HDR 4K")
        store.setTaskbarScreenPlacement(.pinned(selection))

        store.setTaskbarScreenPlacement(.allScreens)

        XCTAssertNotNil(defaults.dictionary(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned"))
        store.setTaskbarScreenPlacement(.pinned(selection))
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarScreenPlacement, .pinned(selection))
    }

    func testTaskbarScreenPlacementSwitchingBackKeepsPinnedSelectionRemembered() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        let selection = PinnedScreenSelection(uuid: "UUID-1", name: "LG HDR 4K")
        store.setTaskbarScreenPlacement(.pinned(selection))

        store.setTaskbarScreenPlacement(.followMouse)

        XCTAssertEqual(store.taskbarScreenPlacement, .followMouse)
        XCTAssertEqual(defaults.string(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"), "followMouse")
        XCTAssertNotNil(
            defaults.dictionary(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned"),
            "remembered 惯例：切回跟随鼠标保留上次选的屏"
        )
    }

    func testAppSettingsStoreInitNeverArmsTaskbarPerDisplaySeed() {
        let defaults = makeDefaults()

        _ = AppSettingsStore(defaults: defaults)

        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.perDisplaySeedPending"))
    }

    func testExplicitUnchangedPlacementChoiceConsumesTaskbarPerDisplaySeed() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        defaults.set(true, forKey: TaskbarIdentity.releaseID + ".taskbarScreen.perDisplaySeedPending")

        store.setTaskbarScreenPlacement(.followMouse)

        XCTAssertFalse(store.taskbarPerDisplaySeedPending)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"))
    }

    func testTaskbarPerDisplaySeedWritesModeAndConsumesMarker() {
        let defaults = makeDefaults()
        defaults.set(true, forKey: TaskbarIdentity.releaseID + ".taskbarScreen.perDisplaySeedPending")
        let store = AppSettingsStore(defaults: defaults)
        store.applyTaskbarPerDisplaySeed()

        XCTAssertEqual(store.taskbarScreenPlacement, .allScreens)
        XCTAssertEqual(store.displayButtonScope, .owningDisplay)
        XCTAssertFalse(store.taskbarPerDisplaySeedPending)
    }

    func testTaskbarPlacementChoiceDoesNotCreateSeedMarkerForUpgrader() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)

        store.setTaskbarScreenPlacement(.allScreens)

        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.taskbarScreen.perDisplaySeedPending"))
    }

    func testPriorUseLineageCannotSeedWindowLift() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)

        store.prepareThemeForFreshInstall(lineage: .priorUse)

        XCTAssertFalse(store.windowLiftEnabled)
        XCTAssertNil(defaults.object(forKey: "io.github.kimchanhyung98.taskbar.windowLiftEnabled"))
    }

    func testExistingProfileWithoutOverflowModeKeepsScrollingUntilChanged() {
        let defaults = makeDefaults()
        let key = TaskbarIdentity.releaseID + ".taskbarOverflowMode"
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.taskbarOverflowMode, .scroll)
        XCTAssertNil(defaults.object(forKey: key))

        store.setTaskbarOverflowMode(.menu)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarOverflowMode, .menu)
        XCTAssertEqual(defaults.string(forKey: key), "menu")

        store.setTaskbarOverflowMode(.scroll)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarOverflowMode, .scroll)
        XCTAssertEqual(defaults.string(forKey: key), "scroll")
    }

    func testUnknownTaskOverflowModeUsesScrollingWithoutOverwritingStoredChoice() {
        let defaults = makeDefaults()
        let key = TaskbarIdentity.releaseID + ".taskbarOverflowMode"
        defaults.set("futureMode", forKey: key)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).taskbarOverflowMode, .scroll)
        XCTAssertEqual(defaults.string(forKey: key), "futureMode")
    }

    func testExistingProfileWithoutPreviewPreferenceKeepsItOffUntilChanged() {
        let defaults = makeDefaults()
        let key = TaskbarIdentity.releaseID + ".windowPreviewsEnabled"
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(store.windowPreviewsEnabled)
        XCTAssertNil(defaults.object(forKey: key))

        store.setWindowPreviewsEnabled(true)
        XCTAssertTrue(AppSettingsStore(defaults: defaults).windowPreviewsEnabled)
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, true)

        store.setWindowPreviewsEnabled(false)
        XCTAssertFalse(AppSettingsStore(defaults: defaults).windowPreviewsEnabled)
        XCTAssertEqual(defaults.object(forKey: key) as? Bool, false)
    }

    func testOptionalGroupingAndGeneralWindowAdjustmentDefaultOffAndPersistIndependently() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(store.groupTasksByApp)
        XCTAssertFalse(store.generalWindowLiftEnabled)

        store.setGroupTasksByApp(true)
        store.setGeneralWindowLiftEnabled(true)
        store.setWindowLiftEnabled(false)
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertTrue(reloaded.groupTasksByApp)
        XCTAssertTrue(reloaded.generalWindowLiftEnabled)
        XCTAssertFalse(reloaded.windowLiftEnabled)

        reloaded.setGroupTasksByApp(false)
        let ungrouped = AppSettingsStore(defaults: defaults)
        XCTAssertFalse(ungrouped.groupTasksByApp)
        XCTAssertTrue(ungrouped.generalWindowLiftEnabled)
    }

    func testStoredMenuScaleRejectsInvalidTypesAndClampsHugeNumericValues() {
        let defaults = makeDefaults()
        let key = "io.github.kimchanhyung98.taskbar.startMenuScale"
        for invalid: Any in [true, "90", Double.infinity] {
            defaults.set(invalid, forKey: key)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).startMenuScale, 100)
        }
        defaults.set(Double.greatestFiniteMagnitude, forKey: key)
        XCTAssertEqual(AppSettingsStore(defaults: defaults).startMenuScale, 150)
    }

    func testUnknownDesktopScopeAndMenuStyleUseDefaultsAndPreserveStoredValues() {
        let defaults = makeDefaults()
        let scopeKey = "io.github.kimchanhyung98.taskbar.taskbarDesktopScope"
        let styleKey = "io.github.kimchanhyung98.taskbar.startMenuStyle"
        defaults.set("futureScope", forKey: scopeKey)
        defaults.set("futureStyle", forKey: styleKey)

        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.taskbarDesktopScope, .allDesktops)
        XCTAssertEqual(store.theme, .windows11)
        XCTAssertEqual(defaults.string(forKey: scopeKey), "futureScope")
        XCTAssertEqual(defaults.string(forKey: styleKey), "futureStyle")
    }

    func testStartMenuSizingAndVisibilitySurviveRestart() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.startMenuScale, 100)
        XCTAssertEqual(store.startMenuFontSize, 13)
        XCTAssertEqual(store.startMenuColumns, 5)
        store.setStartMenuScale(151)
        store.setStartMenuFontSize(5)
        store.setStartMenuColumns(0)
        var preferences = store.startMenuPreferences
        preferences.showsPins = false
        preferences.showsAllApps = false
        preferences.catalogView = .grid
        store.setStartMenuPreferences(preferences)
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.startMenuScale, 150)
        XCTAssertEqual(reloaded.startMenuFontSize, 10)
        XCTAssertEqual(reloaded.startMenuColumns, 3)
        XCTAssertEqual(reloaded.startMenuPreferences, preferences)
    }

    func testStoredMenuStylesKeepTheirFrequentAppHistoryChoice() {
        for theme in TaskbarTheme.allCases {
            for recentIsVisible in [false, true] {
                let defaults = makeDefaults()
                let prefix = TaskbarIdentity.releaseID + "."
                defaults.set(theme.rawValue, forKey: prefix + "startMenuStyle")
                defaults.set(recentIsVisible, forKey: prefix + "showRecentApps")
                let store = AppSettingsStore(defaults: defaults)
                XCTAssertEqual(store.theme, theme)
                XCTAssertEqual(store.showFrequentApps, theme == .windows10 && recentIsVisible)
                store.setShowFrequentApps(true)
                XCTAssertTrue(AppSettingsStore(defaults: defaults).showFrequentApps)
                store.setShowFrequentApps(false)
                XCTAssertFalse(AppSettingsStore(defaults: defaults).showFrequentApps)
                XCTAssertEqual(defaults.string(forKey: prefix + "startMenuStyle"), theme.rawValue)
            }
        }
    }

    func testFrequentAppVisibilityMigratesOnceBeforeRecentVisibilityChanges() {
        for showsRecent in [false, true] {
            let defaults = makeDefaults()
            let prefix = TaskbarIdentity.releaseID + "."
            defaults.set(TaskbarTheme.windows10.rawValue, forKey: prefix + "startMenuStyle")
            defaults.set(showsRecent, forKey: prefix + "showRecentApps")
            let store = AppSettingsStore(defaults: defaults)
            XCTAssertEqual(store.showFrequentApps, showsRecent)

            store.setShowRecentApps(!showsRecent)
            let reloaded = AppSettingsStore(defaults: defaults)
            XCTAssertEqual(reloaded.showRecentApps, !showsRecent)
            XCTAssertEqual(reloaded.showFrequentApps, showsRecent)
        }
    }

    func testStartMenuRatiosAreClampedAndPersisted() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        var preferences = StartMenuPreferences()
        preferences.listFraction = .infinity
        preferences.pinsFraction = -3
        preferences.locked = true
        store.setStartMenuPreferences(preferences)
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.startMenuPreferences.listFraction, 0.4)
        XCTAssertEqual(reloaded.startMenuPreferences.pinsFraction, 0.2)
        XCTAssertTrue(reloaded.startMenuPreferences.locked)
    }

    func testDevelopmentForkMigratesItsOwnSettingsWithoutReplacingNewValues() {
        for domainName in [TaskbarIdentity.releaseID, TaskbarIdentity.debugID] {
            let suite = "test.settings.\(UUID().uuidString)"
            let defaults = IsolatedForkDefaults(suite: suite, domainName: domainName)
            defer { defaults.removePersistentDomain(forName: suite) }
            let oldPrefix = "com.tungsten.edge."
            let newPrefix = TaskbarIdentity.releaseID + "."
            defaults.register(defaults: [newPrefix + "showMenuBarIcon": true])
            defaults.set(44, forKey: oldPrefix + "dockPanelHeight")
            defaults.set(true, forKey: oldPrefix + "showRecentApps")
            defaults.set(false, forKey: newPrefix + "showRecentApps")
            defaults.set(false, forKey: oldPrefix + "showMenuBarIcon")
            defaults.set(false, forKey: oldPrefix + "autoHide.edge.enabled")
            defaults.set(1.5, forKey: newPrefix + "autoHide.edge.delay")
            defaults.set(false, forKey: oldPrefix + "autoHide.nativeDock.enabled")
            defaults.set(15, forKey: oldPrefix + "titleFontSize")

            let store = AppSettingsStore(defaults: defaults, persistentDomainName: domainName)
            XCTAssertEqual(store.dockPanelHeight.points, 44)
            XCTAssertEqual(store.titleFontSize, 15)
            XCTAssertFalse(store.showRecentApps)
            XCTAssertFalse(store.showMenuBarIcon)
            XCTAssertEqual(store.edgeAutoHideDelay, 1.5)
            XCTAssertEqual(store.nativeDockAutoHideDelay, AppSettingsStore.neverHideDelay)
            for key in [
                "dockPanelHeight", "titleFontSize", "showRecentApps", "showMenuBarIcon",
                "autoHide.edge.enabled", "autoHide.nativeDock.enabled",
            ] {
                XCTAssertNil(defaults.object(forKey: oldPrefix + key), key)
            }
            XCTAssertNil(defaults.object(forKey: newPrefix + "autoHide.nativeDock.enabled"))
            store.setTitleFontSize(13)
            let reloaded = AppSettingsStore(defaults: defaults, persistentDomainName: domainName)
            XCTAssertEqual(reloaded.titleFontSize, 13)
            XCTAssertFalse(reloaded.showRecentApps)
            XCTAssertEqual(reloaded.edgeAutoHideDelay, 1.5)
        }
    }

    func testForeignDomainCannotSeedForkSettings() {
        let suite = "test.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldKey = "com.tungsten.edge.dockPanelHeight"
        defaults.set(42, forKey: oldKey)
        for domainName: String? in [nil, suite, "com.tungsten.edge", TaskbarIdentity.releaseID + ".other"] {
            let store = AppSettingsStore(defaults: defaults, persistentDomainName: domainName)
            XCTAssertEqual(store.dockPanelHeight, .default)
            XCTAssertEqual(defaults.integer(forKey: oldKey), 42)
        }
    }

    func testForkMigrationLeavesExcludedAndUnknownLegacyKeysUntouched() {
        let suite = "test.settings.\(UUID().uuidString)"
        let defaults = IsolatedForkDefaults(suite: suite, domainName: TaskbarIdentity.debugID)
        defer { defaults.removePersistentDomain(forName: suite) }
        let oldPrefix = "com.tungsten.edge."
        let newPrefix = TaskbarIdentity.releaseID + "."
        defaults.set("windows10", forKey: oldPrefix + "startMenuStyle")
        defaults.set(true, forKey: oldPrefix + "windowPreviewsEnabled")
        defaults.set("unused", forKey: oldPrefix + "removedOption")

        let store = AppSettingsStore(defaults: defaults, persistentDomainName: TaskbarIdentity.debugID)
        XCTAssertEqual(store.theme, .windows11)
        XCTAssertFalse(store.windowPreviewsEnabled)
        for key in ["startMenuStyle", "windowPreviewsEnabled", "removedOption"] {
            XCTAssertNil(defaults.object(forKey: newPrefix + key), key)
            XCTAssertNotNil(defaults.object(forKey: oldPrefix + key), key)
        }
    }

    func testExportSnapshotMigratesOnlyForkSourcesWithoutChangingTheirDomain() throws {
        for sourceDomain in [TaskbarIdentity.releaseID, TaskbarIdentity.debugID, "com.example.other"] {
            let sourceSuite = "test.settings.source.\(UUID().uuidString)"
            let snapshotSuite = "test.settings.export.\(UUID().uuidString)"
            let source = IsolatedForkDefaults(suite: sourceSuite, domainName: sourceDomain)
            let snapshot = try XCTUnwrap(UserDefaults(suiteName: snapshotSuite))
            defer {
                source.removePersistentDomain(forName: sourceSuite)
                snapshot.removePersistentDomain(forName: snapshotSuite)
            }
            source.set(15, forKey: "com.tungsten.edge.titleFontSize")
            source.set(false, forKey: "io.github.kimchanhyung98.taskbar.showRecentApps")
            source.set(["ja"], forKey: "AppleLanguages")
            let original = try XCTUnwrap(source.persistentDomain(forName: sourceDomain))
            snapshot.setPersistentDomain(original, forName: snapshotSuite)
            let exportedStore = AppSettingsStore(
                defaults: snapshot,
                persistentDomainName: snapshotSuite,
                migrationSourceDomainName: sourceDomain
            )
            let exported = try TaskbarConfiguration.decode(
                TaskbarConfiguration(store: exportedStore, startPins: [], taskbarPins: []).encoded()
            )
            XCTAssertEqual(exported.preferences.titleFontSize, TaskbarIdentity.isAppBundleID(sourceDomain) ? 15 : 12)
            XCTAssertEqual(exported.language, .japanese)
            XCTAssertEqual(
                NSDictionary(dictionary: source.persistentDomain(forName: sourceDomain) ?? [:]),
                NSDictionary(dictionary: original)
            )
            let launched = AppSettingsStore(defaults: source, persistentDomainName: sourceDomain)
            XCTAssertEqual(exported.preferences, TaskbarThemePreferences(store: launched))
        }
    }

    func testTaskbarAndMenuPreferencesClampAndSurviveRestart() {
        let defaults = makeDefaults()
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.dockPanelHeight.points, 30)
        XCTAssertEqual(store.windowLabelWidth.points, 171)
        XCTAssertEqual(store.titleFontSize, 12)
        XCTAssertEqual(store.taskbarTransparency, 50)
        XCTAssertEqual(store.startMenuScale, 100)
        XCTAssertEqual(store.startMenuFontSize, 13)
        XCTAssertEqual(store.startMenuColumns, 5)
        XCTAssertEqual(store.recentAppLimit, 5)
        XCTAssertTrue(store.showsTaskTitles && store.marksWindowState && store.showRecentApps && store.showMenuBarIcon)

        store.setTitleFontSize(99)
        store.setTaskbarTransparency(-1)
        store.setStartMenuScale(151)
        store.setStartMenuFontSize(5)
        store.setStartMenuColumns(0)
        store.setRecentAppLimit(12)
        store.setShowMenuBarIcon(false)
        store.setShowsTaskTitles(false)
        store.setMarksWindowState(false)
        store.setShowRecentApps(false)

        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.titleFontSize, 16)
        XCTAssertEqual(reloaded.taskbarTransparency, 0)
        XCTAssertEqual(reloaded.startMenuScale, 150)
        XCTAssertEqual(reloaded.startMenuFontSize, 10)
        XCTAssertEqual(reloaded.startMenuColumns, 3)
        XCTAssertEqual(reloaded.recentAppLimit, 10)
        XCTAssertFalse(reloaded.showMenuBarIcon)
        XCTAssertFalse(reloaded.showsTaskTitles)
        XCTAssertFalse(reloaded.marksWindowState)
        XCTAssertFalse(reloaded.showRecentApps)
    }

    private func makeDefaults() -> UserDefaults {
        let suiteName = "io.github.kimchanhyung98.taskbar.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
        addTeardownBlock { defaults.removePersistentDomain(forName: suiteName) }
        return defaults
    }
}

private final class IsolatedForkDefaults: UserDefaults {
    private let suite: String
    private let domainName: String

    init(suite: String, domainName: String) {
        self.suite = suite
        self.domainName = domainName
        super.init(suiteName: suite)!
    }

    override func persistentDomain(forName domainName: String) -> [String: Any]? {
        guard domainName == self.domainName else { return nil }
        return super.persistentDomain(forName: suite)
    }
}

/// 只回答「读状态那一刻在不在主线程」：不在 → `.on`。
private struct ThreadProbeLaunchBackend: LaunchAtLoginBackend {
    func readState() -> LaunchAtLoginState { Thread.isMainThread ? .off : .on }
    func setEnabled(_ enabled: Bool) throws {}
    func openSettings() {}
}
