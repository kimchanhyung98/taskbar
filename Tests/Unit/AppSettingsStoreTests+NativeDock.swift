import AppKit
import XCTest

extension AppSettingsStoreTests {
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
            "시스템에서 자동 숨기기를 껐다면 지연 값이 잘못되어도 꺼짐 상태를 유지해야 합니다."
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

    func testNativeApplyRowAppearsOnlyWhenDraftDiffersFromAppliedTier() {
        XCTAssertFalse(AutoHideToggleMenuModel.shouldShowNativeApply(draft: 1.0, applied: 1.0))
        XCTAssertFalse(
            AutoHideToggleMenuModel.shouldShowNativeApply(
                draft: AppSettingsStore.neverHideDelay,
                applied: AppSettingsStore.neverHideDelay
            )
        )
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
            "설정이 일부만 적용됐으면 시스템에서 다시 읽은 값을 사용해야 합니다."
        )
        XCTAssertEqual(
            AutoHideToggleMenuModel.resolvedStoreDelay(
                writeSucceeded: true,
                systemState: nil,
                target: target,
                previous: previous
            ),
            target
        )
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
        XCTAssertTrue(AutoHideToggleMenuModel.nativeDockSectionTitle.contains("⌥⌘D"))
        XCTAssertTrue(AutoHideToggleMenuModel.nativeDockSectionTitle.contains("Dock"))
    }

    func testReconciledStoreDelayAlignsStoreWithSystemTruth() {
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
            "시스템에서 자동 숨기기를 켰다면 음수 지연 값을 항상 표시로 해석하면 안 됩니다."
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
        XCTAssertNil(sandboxedState, "샌드박스에서 읽을 수 없으면 호출자가 저장값을 쓸 수 있도록 nil을 반환해야 합니다.")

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
}

private struct ThreadProbeLaunchBackend: LaunchAtLoginBackend {
    func readState() -> LaunchAtLoginState { Thread.isMainThread ? .off : .on }
    func setEnabled(_ enabled: Bool) throws {}
    func openSettings() {}
}
