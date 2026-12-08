import Combine
import Foundation

/// 세대당 동시 권한 조회를 한 건으로 제한하고 시작·중지 이전에 발행한 결과는 폐기.
/// 5초 주기 조회가 진행 중이면 새 표본을 생략해 메인 스레드 대기 방지. 상실 판정이 늦어질 수 있음.
/// 창 조정 중인 세션은 별도로 0.2초마다 권한을 점검하며, 스냅샷이 없는 유휴 상태에서만 1초 사용.
struct PermissionWatchdogGate {
    private var generation: UInt64 = 0
    private var isRunning = false
    private var isProbeInFlight = false

    mutating func start() {
        generation &+= 1
        isRunning = true
        isProbeInFlight = false
    }

    mutating func stop() {
        generation &+= 1
        isRunning = false
        isProbeInFlight = false
    }

    mutating func beginProbe() -> UInt64? {
        guard isRunning, !isProbeInFlight else { return nil }
        isProbeInFlight = true
        return generation
    }

    mutating func invalidateInFlightProbe() {
        generation &+= 1
        isProbeInFlight = false
    }

    /// 현재 세대의 진행 중인 조회만 완료. 이전 결과는 새 조회의 상태를 바꾸지 않음.
    mutating func completeProbe(generation completedGeneration: UInt64) -> Bool {
        guard completedGeneration == generation, isProbeInFlight else { return false }
        isProbeInFlight = false
        return true
    }
}

/// 권한 상태기가 요청한 앱·창·단축키 동작 실행. 권한 모델과 복구 작업의 수명은 조정기에서 관리.
@MainActor
protocol PermissionEffectHandler: AnyObject {
    func startApp()
    func setActivationPolicy(_ policy: PermissionActivationPolicy)
    func showGuideWindow()
    func updateGuideWindow()
    func closeGuideWindow()
    func openAccessibilitySettings()
    func openApplicationsFolder()
    func startWatchdog()
    func stopWatchdog()
    func freezeLiftSnapshots()
    func unfreezeLiftSnapshots()
    func restoreLiftedWindows(episode: UInt64) async
    func restoreSystemDock()
    func suspendPanelsAndStores()
    func releaseHotKey()
    func registerHotKey()
    func launchNewInstance(episode: UInt64) async -> Result<Void, Error>
    func terminateSelf()
}

/// 권한 안내와 복구 이벤트를 순서대로 처리하고 화면에 필요한 상태만 게시.
@MainActor
final class PermissionRecoveryCoordinator: ObservableObject {
    /// 안내 창이 필요한 단계만 게시. nil이면 창을 닫을 수 있음.
    @Published private(set) var presentation: PermissionPresentation?

    private weak var handler: PermissionEffectHandler?
    private let permissionService: PermissionService
    private let installLocation: AppInstallLocation
    private let now: () -> TimeInterval
    private let makeModel: (PermissionEpisodePurpose, UInt64) -> AccessibilityPermissionModel

    private var machine = PermissionRecoveryMachine()
    private var detector = PermissionLossDetector()
    private var model: AccessibilityPermissionModel?
    private var modelSubscription: AnyCancellable?
    private var recoveryTask: Task<Void, Never>?
    private var onboardingState: PermissionOnboardingState = .waiting

    /// 효과 실행 중 전달된 이벤트는 현재 효과가 끝난 뒤 순서대로 처리.
    private var pendingEvents: [PermissionEvent] = []
    private var isDispatching = false

    var phase: PermissionPhase { machine.phase }

    init(
        handler: PermissionEffectHandler?,
        permissionService: PermissionService,
        installLocation: AppInstallLocation,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        makeModel: ((PermissionEpisodePurpose, UInt64) -> AccessibilityPermissionModel)? = nil
    ) {
        self.handler = handler
        self.permissionService = permissionService
        self.installLocation = installLocation
        self.now = now
        self.makeModel =
            makeModel ?? { _, _ in
                AccessibilityPermissionModel(
                    permissionService: permissionService,
                    installLocation: installLocation
                )
            }
    }

    // MARK: - 앱 생명주기와 사용자 요청

    func launched(trusted: Bool) {
        dispatch(.launched(location: installLocation, trusted: trusted))
    }

    /// 실행 중 권한 표본을 단조 시각과 함께 누적해 상실 지속 여부 판정.
    func sampleTrust(_ trusted: Bool) {
        dispatch(.trustVerdict(detector.record(trusted: trusted, at: now())))
    }

    /// 창 회피의 자체 확인은 동결만 요청하고 상실 확정은 런타임 감시에 맡김.
    func liftDetectedUncertainTrust() {
        dispatch(.trustVerdict(.uncertain))
    }

    func applicationDidBecomeActive() {
        model?.applicationDidBecomeActive()
    }

    func recheck() { dispatch(.recheckRequested) }
    func retryRelaunch() { dispatch(.retryRequested) }
    func quit() { dispatch(.quitRequested) }
    func terminationRequested() { dispatch(.terminationRequested) }
    func openSettings() { dispatch(.openSettingsRequested) }
    func openApplications() { handler?.openApplicationsFolder() }

    // MARK: - 이벤트 전달과 효과 실행

    /// 재진입한 이벤트는 큐에 두고 앞선 상태 전이와 효과를 마친 다음 처리.
    private func dispatch(_ event: PermissionEvent) {
        pendingEvents.append(event)
        guard !isDispatching else { return }
        isDispatching = true
        defer { isDispatching = false }
        while !pendingEvents.isEmpty {
            let previous = machine.phase
            let effects = machine.handle(pendingEvents.removeFirst())
            // 상태기가 수락한 전이만 집계해 반복 표본과 이전 세대의 완료 이벤트 제외.
            switch (previous, machine.phase) {
            case (.running, .suspended), (.uncertain, .suspended):
                TaskbarDiagnostics.record(.permissionLost)
            case (.suspended, .restoringWindows):
                TaskbarDiagnostics.record(.permissionRestored)
            case (.relaunching, .relaunchFailed):
                TaskbarDiagnostics.record(.permissionRelaunchFailed)
            default:
                break
            }
            run(effects)
        }
    }

    /// 상태기가 반환한 효과를 순서대로 적용하고 마지막에 표시 상태 동기화.
    private func run(_ effects: [PermissionEffect]) {
        for effect in effects {
            switch effect {
            case .startApp:
                handler?.startApp()
            case let .setActivationPolicy(policy):
                handler?.setActivationPolicy(policy)
            case .showGuide:
                refreshPresentation()
                handler?.showGuideWindow()
            case .updateGuide:
                refreshPresentation()
                handler?.updateGuideWindow()
            case .closeGuide:
                refreshPresentation()
                handler?.closeGuideWindow()
            case let .startPermissionEpisode(purpose, episode):
                startEpisode(purpose: purpose, episode: episode)
            case .stopPermissionEpisode:
                stopEpisode()
            case .requestSystemPrompt:
                model?.requestSystemPromptIfNeeded()
            case .openSettings:
                handler?.openAccessibilitySettings()
            case .recheckNow:
                model?.checkNow()
            case .startWatchdog:
                detector = PermissionLossDetector()
                handler?.startWatchdog()
            case .stopWatchdog:
                handler?.stopWatchdog()
            case .freezeLift:
                handler?.freezeLiftSnapshots()
            case .unfreezeLift:
                handler?.unfreezeLiftSnapshots()
            case let .restoreLiftedWindows(episode):
                startRestore(episode: episode)
            case .restoreSystemDock:
                handler?.restoreSystemDock()
            case .suspendPanelsAndStores:
                handler?.suspendPanelsAndStores()
            case .releaseHotKey:
                handler?.releaseHotKey()
            case .registerHotKey:
                handler?.registerHotKey()
            case let .launchNewInstance(episode):
                startLaunch(episode: episode)
            case .cancelRecoveryTask:
                recoveryTask?.cancel()
                recoveryTask = nil
            case .terminateSelf:
                handler?.terminateSelf()
            }
        }
        refreshPresentation()
    }

    private func refreshPresentation() {
        let next = PermissionRecoveryMachine.presentation(
            phase: machine.phase,
            onboarding: onboardingState
        )
        if presentation != next { presentation = next }
    }

    // MARK: - 권한 확인 회차 관리

    /// 이전 구독·폴링을 중지하고 새 모델에 현재 세대의 승인 콜백 연결.
    private func startEpisode(purpose: PermissionEpisodePurpose, episode: UInt64) {
        stopEpisode()
        let model = makeModel(purpose, episode)
        self.model = model
        onboardingState = model.state
        modelSubscription = model.$state.sink { [weak self] state in
            guard let self else { return }
            let becameStalled = state == .stalled && self.onboardingState != .stalled
            self.onboardingState = state
            self.refreshPresentation()
            if becameStalled { self.handler?.updateGuideWindow() }
        }
        model.onGranted = { [weak self] in
            self?.dispatch(.grantObserved(episode: episode))
        }
        model.startPolling()
    }

    private func stopEpisode() {
        modelSubscription?.cancel()
        modelSubscription = nil
        model?.onGranted = nil
        model?.stop()
        model = nil
    }

    // MARK: - 창 복원과 앱 재실행

    /// 비동기 창 복원을 현재 복구 작업으로 등록. 취소된 작업의 실행과 완료 이벤트 차단.
    private func startRestore(episode: UInt64) {
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, let handler = self.handler else { return }
            await handler.restoreLiftedWindows(episode: episode)
            guard !Task.isCancelled else { return }
            self.dispatch(.windowsRestored(episode: episode))
        }
    }

    /// 새 인스턴스를 실행한 결과는 취소되지 않은 복구 과정에만 전달.
    private func startLaunch(episode: UInt64) {
        recoveryTask?.cancel()
        recoveryTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let self, let handler = self.handler else { return }
            let result = await handler.launchNewInstance(episode: episode)
            guard !Task.isCancelled else { return }
            switch result {
            case .success:
                self.dispatch(.relaunchSucceeded(episode: episode))
            case let .failure(error):
                self.dispatch(.relaunchFailed(episode: episode, message: error.localizedDescription))
            }
        }
    }
}
