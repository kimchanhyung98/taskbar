import XCTest

@MainActor
final class PermissionOnboardingTests: XCTestCase {
    func testWatchdogInvalidationRejectsSampleFromBeforeLiftUncertainty() {
        var gate = PermissionWatchdogGate()
        gate.start()
        let old = gate.beginProbe()!
        gate.invalidateInFlightProbe()
        let fresh = gate.beginProbe()!
        XCTAssertFalse(gate.completeProbe(generation: old))
        XCTAssertNil(gate.beginProbe(), "old callback must not clear the fresh probe")
        XCTAssertTrue(gate.completeProbe(generation: fresh))
        gate.stop()
        gate.invalidateInFlightProbe()
        XCTAssertNil(gate.beginProbe(), "invalidating a stopped gate must not restart it")
    }

    func testPermissionWatchdogGateRejectsOverlapAndStoppedGeneration() {
        var gate = PermissionWatchdogGate()
        gate.start()
        guard let oldGeneration = gate.beginProbe() else {
            return XCTFail("first probe should start")
        }
        XCTAssertNil(gate.beginProbe())

        gate.stop()
        XCTAssertNil(gate.beginProbe(), "감시 중단 뒤 도착한 타이머는 새 조회를 시작할 수 없음")
        gate.start()
        guard let currentGeneration = gate.beginProbe() else {
            return XCTFail("new generation probe should start")
        }
        XCTAssertFalse(gate.completeProbe(generation: oldGeneration))
        XCTAssertTrue(gate.completeProbe(generation: currentGeneration))
    }

    // MARK: - 앱 실행 위치 분류

    func testClassifiesStableLocations() {
        XCTAssertEqual(location("/Applications/Taskbar.app"), .applications)
        XCTAssertEqual(
            location(NSHomeDirectory() + "/Applications/Taskbar.app"),
            .applications
        )
        // 쓰기 가능한 외장·네트워크 볼륨은 임시 사본으로 오인하지 않음.
        XCTAssertEqual(location("/Volumes/Samsung T7/Taskbar.app", readOnly: false), .other)
        XCTAssertEqual(location("/Users/someone/Downloads/Taskbar.app"), .other)
    }

    func testClassifiesTransientLocations() {
        XCTAssertEqual(location("/Volumes/Taskbar 0.7.0/Taskbar.app", readOnly: true), .readOnlyVolume)
        XCTAssertEqual(
            location("/private/var/folders/ab/AppTranslocation/XYZ/d/Taskbar.app"),
            .appTranslocation
        )
    }

    /// App Translocation은 볼륨 쓰기 가능 여부보다 경로로 먼저 판정.
    func testTranslocationWinsOverVolumeReadability() {
        XCTAssertEqual(
            location("/Volumes/Foo/AppTranslocation/XYZ/d/Taskbar.app", readOnly: false),
            .appTranslocation
        )
    }

    /// 볼륨 정보가 없으면 정상 설치를 차단하지 않도록 쓰기 가능한 위치로 처리.
    func testUnknownVolumeReadabilityIsTreatedAsWritable() {
        XCTAssertEqual(location("/Volumes/Whatever/Taskbar.app", readOnly: nil), .other)
    }

    func testTransientLocationsRejectAccessibilityPrompt() {
        XCTAssertFalse(AppInstallLocation.readOnlyVolume.allowsAccessibilityPrompt)
        XCTAssertFalse(AppInstallLocation.appTranslocation.allowsAccessibilityPrompt)
        XCTAssertTrue(AppInstallLocation.applications.allowsAccessibilityPrompt)
        XCTAssertTrue(AppInstallLocation.other.allowsAccessibilityPrompt)
        XCTAssertTrue(AppInstallLocation.readOnlyVolume.isTransient)
        XCTAssertTrue(AppInstallLocation.appTranslocation.isTransient)
        XCTAssertFalse(AppInstallLocation.applications.isTransient)
    }

    /// 임시 사본은 현재 권한이 있어도 사본 제거 후 권한을 유지할 수 없어 이동 안내 우선.
    func testRelocationWinsEvenWhenTransientCopyIsAlreadyTrusted() {
        let state = PermissionOnboardingState.initial(installLocation: .readOnlyVolume, isTrusted: true)
        XCTAssertEqual(state, .moveToApplications(.readOnlyVolume))
    }

    // MARK: - 권한 안내 상태 전환

    func testWaitingBecomesStalledAtEightSecondsAndGrantedWhenTrusted() {
        let waiting = PermissionOnboardingState.waiting
        XCTAssertEqual(waiting.updated(isTrusted: false, elapsed: 7.999, stallAfter: 8), .waiting)
        XCTAssertEqual(waiting.updated(isTrusted: false, elapsed: 8, stallAfter: 8), .stalled)
        XCTAssertEqual(waiting.updated(isTrusted: true, elapsed: 99, stallAfter: 8), .granted)
    }

    func testMoveToApplicationsNeverLeavesItsBranch() {
        let state = PermissionOnboardingState.moveToApplications(.appTranslocation)
        XCTAssertEqual(state.updated(isTrusted: true, elapsed: 99, stallAfter: 8), state)
    }

    // MARK: - 권한 상태 주기적 확인

    func testSlowPermissionCheckKeepsMainThreadFreeAndIgnoresGrantAfterQuit() async {
        let started = expectation(description: "권한 조회 시작")
        started.assertForOverFulfill = true
        let resume = DispatchSemaphore(value: 0)
        let finished = expectation(description: "중단한 조회 반환")
        let service = PermissionService(trustCheck: {
            XCTAssertFalse(Thread.isMainThread)
            started.fulfill()
            guard !Thread.isMainThread else {
                finished.fulfill()
                return true
            }
            _ = resume.wait(timeout: .now() + 3)
            finished.fulfill()
            return true
        })
        let model = AccessibilityPermissionModel(
            permissionService: service,
            installLocation: .applications,
            initialTrusted: false
        )
        model.onGranted = { XCTFail("종료 뒤 도착한 권한으로 작업표시줄을 시작함") }
        model.startPolling()
        await fulfillment(of: [started], timeout: 1)
        model.applicationDidBecomeActive()
        let pending = model.checkNow()
        model.stop()
        XCTAssertNil(model.checkNow())
        resume.signal()
        await pending?.value
        await fulfillment(of: [finished], timeout: 1)
        XCTAssertEqual(model.state, .waiting)
    }

    func testTransientCopyNeverChecksOrRequestsPermission() {
        let spy = PermissionSpy(trusted: false)
        let model = AccessibilityPermissionModel(
            permissionService: spy.service,
            installLocation: .readOnlyVolume,
            initialTrusted: false,
            now: { 0 }
        )
        model.startPolling()
        model.requestSystemPromptIfNeeded()
        model.checkNow()

        XCTAssertEqual(spy.promptCount, 0)
        XCTAssertEqual(model.state, .moveToApplications(.readOnlyVolume))
    }

    func testStableCopyRequestsNativePromptAtMostOnce() {
        let spy = PermissionSpy(trusted: false)
        let model = AccessibilityPermissionModel(
            permissionService: spy.service,
            installLocation: .applications,
            initialTrusted: false,
            now: { 0 }
        )
        model.requestSystemPromptIfNeeded()
        model.requestSystemPromptIfNeeded()

        XCTAssertEqual(spy.promptCount, 1)
    }

    func testPollingTransitionsToStalledAfterEightSeconds() async {
        let spy = PermissionSpy(trusted: false)
        var clock: TimeInterval = 0
        let model = AccessibilityPermissionModel(
            permissionService: spy.service,
            installLocation: .applications,
            initialTrusted: false,
            now: { clock },
            stallAfter: 8
        )
        model.startPolling()
        XCTAssertEqual(model.state, .waiting)

        clock = 7.999
        await model.checkNow()?.value
        XCTAssertEqual(model.state, .waiting)

        clock = 8
        await model.checkNow()?.value
        XCTAssertEqual(model.state, .stalled)
        model.stop()
    }

    func testActivationRechecksAndGrantCallbackIsOneShot() async {
        let spy = PermissionSpy(trusted: false)
        let model = AccessibilityPermissionModel(
            permissionService: spy.service,
            installLocation: .applications,
            initialTrusted: false,
            now: { 0 }
        )
        var grants = 0
        model.onGranted = { grants += 1 }
        model.startPolling()
        await model.checkNow()?.value
        XCTAssertEqual(grants, 0)

        spy.trusted = true
        model.applicationDidBecomeActive()
        model.applicationDidBecomeActive()
        await model.checkNow()?.value

        XCTAssertEqual(grants, 1)
        XCTAssertEqual(model.state, .granted)
    }

    // MARK: - 권한 해제 확정 전 반복 확인

    func testFirstFalseIsUncertainAndTwoSustainedFalsesAreLost() {
        var detector = PermissionLossDetector()
        XCTAssertEqual(detector.record(trusted: true, at: 0), .stable)
        XCTAssertEqual(detector.record(trusted: false, at: 10), .uncertain)
        // 두 번 연속 실패해도 최소 간격이 지나지 않았으면 권한 상실로 확정하지 않음.
        XCTAssertEqual(detector.record(trusted: false, at: 14.999), .uncertain)
        XCTAssertEqual(detector.record(trusted: false, at: 15), .lost)
    }

    func testSingleFalseNeverBecomesLostNoMatterHowLate() {
        var detector = PermissionLossDetector()
        XCTAssertEqual(detector.record(trusted: false, at: 0), .uncertain)
        XCTAssertEqual(detector.record(trusted: true, at: 100), .stable)
        // 정상 응답 이후의 실패는 횟수와 경과 시간을 새로 계산.
        XCTAssertEqual(detector.record(trusted: false, at: 200), .uncertain)
    }

    func testTrueResetsTheAnchor() {
        var detector = PermissionLossDetector()
        _ = detector.record(trusted: false, at: 0)
        _ = detector.record(trusted: true, at: 1)
        XCTAssertEqual(detector.record(trusted: false, at: 2), .uncertain)
        XCTAssertEqual(detector.record(trusted: false, at: 6.999), .uncertain)
        XCTAssertEqual(detector.record(trusted: false, at: 7), .lost)
    }

    /// 순서가 뒤바뀐 표본이 최초 실패 시각을 이동시켜 판정을 늦추지 않도록 유지.
    func testEarlyArrivingFalseDoesNotResetTheAnchor() {
        var detector = PermissionLossDetector()
        XCTAssertEqual(detector.record(trusted: false, at: 10), .uncertain)
        XCTAssertEqual(detector.record(trusted: false, at: 5), .uncertain)
        XCTAssertEqual(detector.record(trusted: false, at: 15), .lost)
    }

    // MARK: - 권한 상태별 전환과 후속 동작

    func testTransientLaunchNeverPromptsOrStartsApp() {
        var machine = PermissionRecoveryMachine()
        let effects = machine.handle(.launched(location: .readOnlyVolume, trusted: false))

        XCTAssertEqual(machine.phase, .transientShell(.readOnlyVolume))
        XCTAssertEqual(effects, [.setActivationPolicy(.regular), .showGuide])
        XCTAssertFalse(effects.contains(.requestSystemPrompt))
        XCTAssertFalse(effects.contains(.startApp))
    }

    func testTrustedLaunchStartsAppAndWatchdog() {
        var machine = PermissionRecoveryMachine()
        let effects = machine.handle(.launched(location: .applications, trusted: true))

        XCTAssertEqual(machine.phase, .running)
        XCTAssertEqual(effects, [.setActivationPolicy(.accessory), .startApp, .startWatchdog])
    }

    func testInitialGrantContinuesInProcessWithoutRelaunch() {
        var machine = PermissionRecoveryMachine()
        _ = machine.handle(.launched(location: .applications, trusted: false))
        guard case let .onboarding(episode) = machine.phase else { return XCTFail("expected onboarding") }

        let effects = machine.handle(.grantObserved(episode: episode))
        XCTAssertEqual(machine.phase, .running)
        XCTAssertTrue(effects.contains(.startApp))
        XCTAssertFalse(effects.contains(.launchNewInstance(episode: episode)))
        XCTAssertFalse(effects.contains(.restoreLiftedWindows(episode: episode)))
    }

    func testFirstFalseFreezesLiftAndRecoveredTrustUnfreezes() {
        var machine = runningMachine()
        XCTAssertEqual(machine.handle(.trustVerdict(.uncertain)), [.freezeLift])
        XCTAssertEqual(machine.phase, .uncertain)
        XCTAssertEqual(machine.handle(.trustVerdict(.stable)), [.unfreezeLift])
        XCTAssertEqual(machine.phase, .running)
    }

    func testLostTrustSuspendsAndOnlyRequestsPermissionOnUserAction() {
        var machine = runningMachine()
        _ = machine.handle(.trustVerdict(.uncertain))
        let effects = machine.handle(.trustVerdict(.lost))

        guard case let .suspended(episode) = machine.phase else { return XCTFail("expected suspended") }
        XCTAssertEqual(
            effects,
            [
                .stopWatchdog,
                .freezeLift,
                .suspendPanelsAndStores,
                .restoreSystemDock,
                .setActivationPolicy(.regular),
                .showGuide,
                .startPermissionEpisode(purpose: .runtimeRecovery, episode: episode),
            ]
        )
        XCTAssertEqual(machine.handle(.recheckRequested), [.recheckNow])
        XCTAssertEqual(machine.handle(.openSettingsRequested), [.requestSystemPrompt, .openSettings])
    }

    func testRecoveryRestoresWindowsBeforeReleasingHotKeyAndRelaunching() {
        var machine = suspendedMachine()
        guard case let .suspended(episode) = machine.phase else { return XCTFail("expected suspended") }

        let granted = machine.handle(.grantObserved(episode: episode))
        XCTAssertEqual(machine.phase, .restoringWindows(episode: episode))
        XCTAssertTrue(granted.contains(.restoreLiftedWindows(episode: episode)))

        let restored = machine.handle(.windowsRestored(episode: episode))
        XCTAssertEqual(machine.phase, .relaunching(episode: episode))
        XCTAssertEqual(restored, [.updateGuide, .releaseHotKey, .launchNewInstance(episode: episode)])

        XCTAssertEqual(machine.handle(.relaunchSucceeded(episode: episode)), [.terminateSelf])
    }

    func testRepeatedEventsDuringRelaunchDoNotStartASecondRelaunch() {
        var machine = relaunchingMachine()
        guard case let .relaunching(episode) = machine.phase else { return XCTFail("expected relaunching") }

        XCTAssertEqual(machine.handle(.grantObserved(episode: episode)), [])
        XCTAssertEqual(machine.handle(.windowsRestored(episode: episode)), [])
        XCTAssertEqual(machine.handle(.trustVerdict(.lost)), [])
        XCTAssertEqual(machine.phase, .relaunching(episode: episode))
    }

    func testStaleEpisodeCompletionsAreDropped() {
        var machine = relaunchingMachine()
        guard case let .relaunching(episode) = machine.phase else { return XCTFail("expected relaunching") }

        XCTAssertEqual(machine.handle(.relaunchSucceeded(episode: episode &- 1)), [])
        XCTAssertEqual(machine.handle(.relaunchFailed(episode: episode &+ 1, message: "x")), [])
        XCTAssertEqual(machine.phase, .relaunching(episode: episode))
    }

    func testRelaunchFailureKeepsOldInstanceAliveAndGivesTheHotKeyBack() {
        var machine = relaunchingMachine()
        guard case let .relaunching(episode) = machine.phase else { return XCTFail("expected relaunching") }

        let effects = machine.handle(.relaunchFailed(episode: episode, message: "앱을 찾을 수 없습니다"))
        XCTAssertEqual(machine.phase, .relaunchFailed(episode: episode, message: "앱을 찾을 수 없습니다"))
        XCTAssertEqual(effects, [.registerHotKey, .updateGuide])
        XCTAssertFalse(effects.contains(.terminateSelf))
    }

    /// 실패 후 복원된 단축키는 재시도 시 다시 해제한 뒤 새 인스턴스 실행.
    func testRetryReleasesTheHotKeyAgain() {
        var machine = relaunchingMachine()
        guard case let .relaunching(episode) = machine.phase else { return XCTFail("expected relaunching") }
        _ = machine.handle(.relaunchFailed(episode: episode, message: "앱을 찾을 수 없습니다"))

        let effects = machine.handle(.retryRequested)
        XCTAssertEqual(machine.phase, .relaunching(episode: episode))
        XCTAssertEqual(effects, [.updateGuide, .releaseHotKey, .launchNewInstance(episode: episode)])
    }

    func testTerminationPreemptsEverythingAndSwallowsLateEvents() {
        var machine = relaunchingMachine()
        guard case let .relaunching(episode) = machine.phase else { return XCTFail("expected relaunching") }

        let effects = machine.handle(.terminationRequested)
        XCTAssertEqual(machine.phase, .terminating)
        XCTAssertEqual(effects, [.stopWatchdog, .cancelRecoveryTask, .stopPermissionEpisode])

        XCTAssertEqual(machine.handle(.windowsRestored(episode: episode)), [])
        XCTAssertEqual(machine.handle(.relaunchSucceeded(episode: episode)), [])
        XCTAssertEqual(machine.handle(.retryRequested), [])
    }

    // MARK: - 상태별 권한 안내 표시

    /// 최초 권한 허용은 현재 프로세스에서 계속 실행하므로 창 복원·재시작이 필요한 복구 안내와 구분.
    func testStalledAndRecoveryStalledArePresentedSeparately() {
        XCTAssertEqual(
            PermissionRecoveryMachine.presentation(phase: .onboarding(episode: 1), onboarding: .stalled),
            .stalled
        )
        XCTAssertEqual(
            PermissionRecoveryMachine.presentation(phase: .suspended(episode: 2), onboarding: .stalled),
            .recoveryStalled
        )
        XCTAssertEqual(
            PermissionRecoveryMachine.presentation(phase: .onboarding(episode: 1), onboarding: .waiting),
            .waiting
        )
        XCTAssertEqual(
            PermissionRecoveryMachine.presentation(phase: .suspended(episode: 2), onboarding: .waiting),
            .recoveryWaiting
        )
    }

    func testNoGuideWhileRunning() {
        XCTAssertNil(PermissionRecoveryMachine.presentation(phase: .running, onboarding: .waiting))
        XCTAssertNil(PermissionRecoveryMachine.presentation(phase: .uncertain, onboarding: .waiting))
        XCTAssertNil(PermissionRecoveryMachine.presentation(phase: .terminating, onboarding: .stalled))
    }

    // MARK: - 권한 복구 회차 간 상태 분리

    func testLiftSelfCheckResumesOnNextHealthyWatchdogSample() {
        let handler = EffectSpy()
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: PermissionSpy(trusted: true).service,
            installLocation: .applications
        )
        coordinator.launched(trusted: true)
        coordinator.liftDetectedUncertainTrust()
        XCTAssertEqual(coordinator.phase, .uncertain)
        coordinator.sampleTrust(true)
        XCTAssertEqual(coordinator.phase, .running)
        XCTAssertEqual(handler.calls.suffix(2), ["freezeLift", "unfreezeLift"])
    }

    func testLiftSelfCheckDoesNotCountTowardsSustainedWatchdogLoss() {
        var clock: TimeInterval = 0
        let handler = EffectSpy()
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: PermissionSpy(trusted: false).service,
            installLocation: .applications,
            now: { clock }
        )
        defer { coordinator.terminationRequested() }
        coordinator.launched(trusted: true)
        coordinator.liftDetectedUncertainTrust()
        clock = 5
        coordinator.sampleTrust(false)
        XCTAssertEqual(coordinator.phase, .uncertain)
        XCTAssertFalse(handler.calls.contains("suspendPanelsAndStores"))
        clock = 10
        coordinator.sampleTrust(false)
        XCTAssertEqual(coordinator.phase, .suspended(episode: 1))
    }

    /// 최초 안내와 런타임 복구는 각각 새 모델에서 사용자 요청을 한 번만 전달.
    func testRecoveryOnlyPromptsOnceWhenUserOpensSettings() async {
        let diagnostics = observeDiagnostics()
        var clock: TimeInterval = 0
        let spy = PermissionSpy(trusted: false)
        let handler = EffectSpy()
        var made: [AccessibilityPermissionModel] = []

        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: spy.service,
            installLocation: .applications,
            now: { clock },
            makeModel: { _, _ in
                let model = AccessibilityPermissionModel(
                    permissionService: spy.service,
                    installLocation: .applications,
                    now: { clock }
                )
                made.append(model)
                return model
            }
        )

        coordinator.launched(trusted: false)
        XCTAssertEqual(made.count, 1)
        XCTAssertEqual(spy.promptCount, 1)
        XCTAssertEqual(coordinator.presentation, .waiting)
        let staleGrant = made[0].onGranted
        await made[0].checkNow()?.value

        // 최초 권한 허용은 현재 프로세스에서 계속 시작, 새 실행이나 창 복원 없이 진행.
        spy.trusted = true
        await made[0].checkNow()?.value
        XCTAssertTrue(handler.calls.contains("startApp"))
        XCTAssertFalse(handler.calls.contains("launchNewInstance"))
        XCTAssertNil(coordinator.presentation)
        XCTAssertTrue(diagnostics.events.isEmpty)

        // 실행 중 첫 실패는 스냅샷만 동결, 충분한 간격의 두 번째 실패에서 운영 중단.
        spy.trusted = false
        clock = 10
        coordinator.sampleTrust(false)
        XCTAssertEqual(handler.calls.last, "freezeLift")
        XCTAssertFalse(handler.calls.contains("restoreSystemDock"))
        XCTAssertNil(coordinator.presentation)
        XCTAssertTrue(diagnostics.events.isEmpty)

        clock = 20
        coordinator.sampleTrust(false)

        XCTAssertEqual(made.count, 2)
        XCTAssertFalse(made[0] === made[1])
        XCTAssertEqual(spy.promptCount, 1)
        XCTAssertEqual(coordinator.presentation, .recoveryWaiting)
        XCTAssertTrue(handler.calls.contains("suspendPanelsAndStores"))
        XCTAssertTrue(handler.calls.contains("stopWatchdog"))
        XCTAssertEqual(diagnostics.events, [.permissionLost])

        // 반복 표본과 이전 안내 모델의 승인 콜백은 새 복구 단계에 영향을 주지 않음.
        coordinator.sampleTrust(false)
        coordinator.recheck()
        XCTAssertEqual(handler.calls.filter { $0 == "restoreSystemDock" }.count, 1)
        XCTAssertEqual(spy.promptCount, 1)
        coordinator.openSettings()
        coordinator.openSettings()
        XCTAssertEqual(spy.promptCount, 2)
        staleGrant?()
        XCTAssertEqual(coordinator.phase, .suspended(episode: 2))
        XCTAssertEqual(diagnostics.events, [.permissionLost])

        let currentGrant = made[1].onGranted
        await made[1].checkNow()?.value
        spy.trusted = true
        await made[1].checkNow()?.value
        let phaseBeforeDuplicateGrant = coordinator.phase
        let callsBeforeDuplicateGrant = handler.calls
        currentGrant?()
        XCTAssertEqual(coordinator.phase, phaseBeforeDuplicateGrant)
        XCTAssertEqual(handler.calls, callsBeforeDuplicateGrant)
        XCTAssertEqual(diagnostics.events, [.permissionLost, .permissionRestored])

        // 남은 폴링 타이머를 종료해 다음 테스트로 유출 방지.
        coordinator.quit()
    }

    func testTerminationBeforeQueuedRestoreStartsSkipsRestoration() async {
        var clock: TimeInterval = 0
        let spy = PermissionSpy(trusted: false)
        let handler = EffectSpy()
        var model: AccessibilityPermissionModel?
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: spy.service,
            installLocation: .applications,
            now: { clock },
            makeModel: { _, _ in
                let created = AccessibilityPermissionModel(
                    permissionService: spy.service,
                    installLocation: .applications
                )
                model = created
                return created
            }
        )
        coordinator.launched(trusted: true)
        coordinator.sampleTrust(false)
        clock = 5
        coordinator.sampleTrust(false)

        let restore = expectation(description: "Cancelled restoration must not start")
        restore.isInverted = true
        handler.onRestore = { restore.fulfill() }
        model?.onGranted?()
        XCTAssertEqual(coordinator.phase, .restoringWindows(episode: 1))
        // MainActor를 양보하기 전에 종료해 예약된 복원 작업의 진입 자체를 취소.
        coordinator.terminationRequested()
        await fulfillment(of: [restore], timeout: 0.1)

        XCTAssertEqual(coordinator.phase, .terminating)
        XCTAssertFalse(handler.calls.contains("restoreLiftedWindows"))
        XCTAssertFalse(handler.calls.contains("launchNewInstance"))
    }

    func testTerminationBeforeQueuedLaunchStartsSkipsNewInstance() async {
        let diagnostics = observeDiagnostics()
        var clock: TimeInterval = 0
        let spy = PermissionSpy(trusted: false)
        let handler = EffectSpy()
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: spy.service,
            installLocation: .applications,
            now: { clock }
        )
        coordinator.launched(trusted: true)
        coordinator.sampleTrust(false)
        clock = 5
        coordinator.sampleTrust(false)

        let termination = expectation(description: "Termination requested before queued launch")
        let launch = expectation(description: "Cancelled launch must not start")
        launch.isInverted = true
        handler.onLaunch = { launch.fulfill() }
        handler.onReleaseHotKey = {
            // 재실행 효과 처리 중 종료 이벤트를 넣어 같은 MainActor 턴에서 예약 작업 취소.
            coordinator.terminationRequested()
            termination.fulfill()
        }
        defer { handler.onReleaseHotKey = nil }
        spy.trusted = true
        coordinator.recheck()
        await fulfillment(of: [termination, launch], timeout: 0.1)

        XCTAssertEqual(coordinator.phase, .terminating)
        XCTAssertEqual(handler.calls.filter { $0 == "restoreLiftedWindows" }.count, 1)
        XCTAssertFalse(handler.calls.contains("launchNewInstance"))
        XCTAssertEqual(diagnostics.events, [.permissionLost, .permissionRestored])
    }

    func testStalledGuideResizesOnceWhenTroubleshootingAppears() async {
        let spy = PermissionSpy(trusted: false)
        let handler = EffectSpy()
        var clock: TimeInterval = 0
        var model: AccessibilityPermissionModel?
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: spy.service,
            installLocation: .applications,
            makeModel: { _, _ in
                let created = AccessibilityPermissionModel(
                    permissionService: spy.service,
                    installLocation: .applications,
                    now: { clock }
                )
                model = created
                return created
            }
        )
        defer { coordinator.terminationRequested() }
        coordinator.launched(trusted: false)
        await model?.checkNow()?.value
        XCTAssertEqual(coordinator.presentation, .waiting)
        XCTAssertFalse(handler.calls.contains("updateGuide"))
        clock = 8
        await model?.checkNow()?.value
        XCTAssertEqual(coordinator.presentation, .stalled)
        XCTAssertEqual(handler.calls.filter { $0 == "updateGuide" }.count, 1)
        await model?.checkNow()?.value
        XCTAssertEqual(handler.calls.filter { $0 == "updateGuide" }.count, 1)
    }

    func testTransientCopyCoordinatorNeitherTerminatesNorPrompts() {
        let spy = PermissionSpy(trusted: false)
        let handler = EffectSpy()
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: spy.service,
            installLocation: .appTranslocation
        )

        coordinator.launched(trusted: false)

        XCTAssertEqual(coordinator.presentation, .moveToApplications(.appTranslocation))
        XCTAssertEqual(spy.promptCount, 0)
        XCTAssertFalse(handler.calls.contains("startApp"))
        XCTAssertFalse(handler.calls.contains("startWatchdog"))
    }

    private func location(_ path: String, readOnly: Bool? = false) -> AppInstallLocation {
        AppInstallLocation(
            bundleURL: URL(fileURLWithPath: path, isDirectory: true),
            isReadOnlyVolume: { _ in readOnly }
        )
    }

    private func runningMachine() -> PermissionRecoveryMachine {
        var machine = PermissionRecoveryMachine()
        _ = machine.handle(.launched(location: .applications, trusted: true))
        return machine
    }

    private func suspendedMachine() -> PermissionRecoveryMachine {
        var machine = runningMachine()
        _ = machine.handle(.trustVerdict(.uncertain))
        _ = machine.handle(.trustVerdict(.lost))
        return machine
    }

    private func relaunchingMachine() -> PermissionRecoveryMachine {
        var machine = suspendedMachine()
        guard case let .suspended(episode) = machine.phase else { return machine }
        _ = machine.handle(.grantObserved(episode: episode))
        _ = machine.handle(.windowsRestored(episode: episode))
        return machine
    }
    func testRelaunchFailureIsRecordedOnceDespiteRepeatedPermissionChecks() async {
        let diagnostics = observeDiagnostics()
        var clock: TimeInterval = 0
        let spy = PermissionSpy(trusted: false)
        let handler = EffectSpy()
        handler.launchResult = .failure(NSError(domain: "PermissionTest", code: 1))
        let coordinator = PermissionRecoveryCoordinator(
            handler: handler,
            permissionService: spy.service,
            installLocation: .applications,
            now: { clock }
        )
        defer { coordinator.terminationRequested() }
        coordinator.launched(trusted: true)
        coordinator.sampleTrust(false)
        clock = 5
        coordinator.sampleTrust(false)

        let failed = expectation(description: "Relaunch failed and hotkey was restored")
        handler.onRegisterHotKey = { failed.fulfill() }
        spy.trusted = true
        coordinator.recheck()
        await fulfillment(of: [failed], timeout: 1)
        coordinator.sampleTrust(false)
        coordinator.recheck()

        guard case .relaunchFailed = coordinator.phase else { return XCTFail("expected relaunch failure") }
        XCTAssertEqual(handler.calls.filter { $0 == "launchNewInstance" }.count, 1)
        XCTAssertEqual(diagnostics.events, [.permissionLost, .permissionRestored, .permissionRelaunchFailed])
    }

    private func observeDiagnostics() -> PermissionDiagnosticsSpy {
        let spy = PermissionDiagnosticsSpy()
        let observer = TaskbarDiagnostics.observe { event, _ in spy.record(event) }
        addTeardownBlock { TaskbarDiagnostics.removeObserver(observer) }
        return spy
    }

}

/// 부작용 호출 순서만 기록하는 대역.
@MainActor
private final class EffectSpy: PermissionEffectHandler {
    var calls: [String] = []
    var launchResult: Result<Void, Error> = .success(())
    var onRestore: (() -> Void)?
    var onLaunch: (() -> Void)?
    var onReleaseHotKey: (() -> Void)?
    var onRegisterHotKey: (() -> Void)?

    func startApp() { calls.append("startApp") }
    func setActivationPolicy(_ policy: PermissionActivationPolicy) { calls.append("policy:\(policy)") }
    func showGuideWindow() { calls.append("showGuide") }
    func updateGuideWindow() { calls.append("updateGuide") }
    func closeGuideWindow() { calls.append("closeGuide") }
    func openAccessibilitySettings() { calls.append("openSettings") }
    func openApplicationsFolder() { calls.append("openApplications") }
    func startWatchdog() { calls.append("startWatchdog") }
    func stopWatchdog() { calls.append("stopWatchdog") }
    func freezeLiftSnapshots() { calls.append("freezeLift") }
    func unfreezeLiftSnapshots() { calls.append("unfreezeLift") }
    func restoreLiftedWindows(episode: UInt64) async {
        calls.append("restoreLiftedWindows")
        onRestore?()
    }
    func restoreSystemDock() { calls.append("restoreSystemDock") }
    func suspendPanelsAndStores() { calls.append("suspendPanelsAndStores") }
    func releaseHotKey() {
        calls.append("releaseHotKey")
        onReleaseHotKey?()
    }
    func registerHotKey() {
        calls.append("registerHotKey")
        onRegisterHotKey?()
    }
    func launchNewInstance(episode: UInt64) async -> Result<Void, Error> {
        calls.append("launchNewInstance")
        onLaunch?()
        return launchResult
    }
    func terminateSelf() { calls.append("terminateSelf") }
}

/// 권한 안내 횟수를 기록하고 신뢰 상태를 바꾸는 대역.
private final class PermissionSpy {
    private let lock = NSLock()
    private var currentTrust: Bool
    var trusted: Bool {
        get { lock.withLock { currentTrust } }
        set { lock.withLock { currentTrust = newValue } }
    }
    private(set) var promptCount = 0

    init(trusted: Bool) {
        self.currentTrust = trusted
    }

    /// 1초 주기 폴링이 테스트 종료 뒤에도 실행될 수 있어 대역을 강하게 참조.
    var service: PermissionService {
        PermissionService(
            trustCheck: { self.trusted },
            promptRequest: {
                self.promptCount += 1
                return self.trusted
            },
            readOnlyVolumeCheck: { _ in false }
        )
    }
}

private final class PermissionDiagnosticsSpy: @unchecked Sendable {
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
