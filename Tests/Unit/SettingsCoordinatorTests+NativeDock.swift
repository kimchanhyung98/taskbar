import AppKit
import XCTest

extension SettingsCoordinatorTests {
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
        native.applyError = SettingsTestError.failed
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
        native.applyError = SettingsTestError.failed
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
        native.restoreError = SettingsTestError.failed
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

            let error = await coordinator.startNativeDockSession(after: {
                previousStore.setNativeDockRequestedDelay(previousInstanceChoice)
            })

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
        previous.restoreError = SettingsTestError.failed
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

        native.applyError = SettingsTestError.failed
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

        let startupError = await coordinator.startNativeDockSession { throw SettingsTestError.failed }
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
        native.restoreError = SettingsTestError.failed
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
        let startup = Task { await coordinator.startNativeDockSession(after: { await gate.wait() }) }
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
        let startup = Task { await coordinator.startNativeDockSession(after: { await gate.wait() }) }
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
        native.restoreError = SettingsTestError.failed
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
        native.applyError = SettingsTestError.failed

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

        native.applyError = SettingsTestError.failed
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
