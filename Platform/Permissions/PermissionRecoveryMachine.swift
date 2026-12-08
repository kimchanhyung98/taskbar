import Foundation

// MARK: - 권한 상태·이벤트·효과

enum PermissionActivationPolicy: Equatable {
    /// Dock 아이콘을 표시하지 않는 정상 실행 정책.
    case accessory
    /// 안내 창을 전면에 표시할 때 사용하는 일반 앱 정책.
    case regular
}

enum PermissionEpisodePurpose: Equatable {
    case initialLaunch
    case runtimeRecovery
}

/// 권한 대기마다 새 세대 번호를 발급해 이전 비동기 작업의 완료를 구분.
/// 종료 대기 중에도 이벤트 루프가 실행되므로 복구 완료 시 단계와 세대가 모두 일치해야 전이.
enum PermissionPhase: Equatable {
    case idle
    /// 읽기 전용 볼륨·App Translocation 사본에서 이동 안내만 표시하는 단계.
    case transientShell(AppInstallLocation)
    case onboarding(episode: UInt64)
    case running
    /// 한 번 미승인으로 판정되어 화면은 유지하고 창 스냅샷을 동결한 상태.
    case uncertain
    case suspended(episode: UInt64)
    case restoringWindows(episode: UInt64)
    case relaunching(episode: UInt64)
    case relaunchFailed(episode: UInt64, message: String)
    case terminating
}

enum PermissionEvent: Equatable {
    case launched(location: AppInstallLocation, trusted: Bool)
    case trustVerdict(PermissionLossDetector.Verdict)
    case grantObserved(episode: UInt64)
    case windowsRestored(episode: UInt64)
    case relaunchSucceeded(episode: UInt64)
    case relaunchFailed(episode: UInt64, message: String)
    case retryRequested
    case openSettingsRequested
    case recheckRequested
    case quitRequested
    case terminationRequested
}

enum PermissionEffect: Equatable {
    case startApp
    case setActivationPolicy(PermissionActivationPolicy)
    case showGuide
    case updateGuide
    case closeGuide
    case startPermissionEpisode(purpose: PermissionEpisodePurpose, episode: UInt64)
    case stopPermissionEpisode
    case requestSystemPrompt
    case openSettings
    case recheckNow
    case startWatchdog
    case stopWatchdog
    case freezeLift
    case unfreezeLift
    case restoreLiftedWindows(episode: UInt64)
    case restoreSystemDock
    case suspendPanelsAndStores
    case releaseHotKey
    case registerHotKey
    case launchNewInstance(episode: UInt64)
    case cancelRecoveryTask
    case terminateSelf
}

/// 권한 안내 창의 표시 상태. 최초 승인 후에는 즉시 시작하며 실행 중 복구에서만 창 복원과 재실행 안내.
enum PermissionPresentation: Equatable {
    case moveToApplications(AppInstallLocation)
    case waiting
    case stalled
    case recoveryWaiting
    case recoveryStalled
    case restoringWindows
    case relaunching
    case relaunchFailed(message: String)
}

// MARK: - 권한 복구 상태 전이

/// 이벤트에 따른 다음 단계와 순서 있는 효과를 결정. 실제 AppKit 호출은 조정기가 담당.
struct PermissionRecoveryMachine: Equatable {
    private(set) var phase: PermissionPhase = .idle
    private var episodeCounter: UInt64 = 0

    init() {}

    mutating func handle(_ event: PermissionEvent) -> [PermissionEffect] {
        // 종료 결정 이후 도착한 이벤트로 새 인스턴스가 실행되지 않도록 전이 중단.
        if case .terminating = phase { return [] }

        switch event {
        case .terminationRequested:
            phase = .terminating
            return [.stopWatchdog, .cancelRecoveryTask, .stopPermissionEpisode]

        case .quitRequested:
            phase = .terminating
            return [.stopWatchdog, .cancelRecoveryTask, .stopPermissionEpisode, .terminateSelf]

        case let .launched(location, trusted):
            return handleLaunched(location: location, trusted: trusted)

        case let .trustVerdict(verdict):
            return handleTrustVerdict(verdict)

        case let .grantObserved(episode):
            return handleGrantObserved(episode: episode)

        case let .windowsRestored(episode):
            guard case let .restoringWindows(current) = phase, current == episode else { return [] }
            phase = .relaunching(episode: current)
            return [.updateGuide, .releaseHotKey, .launchNewInstance(episode: current)]

        case let .relaunchSucceeded(episode):
            guard case let .relaunching(current) = phase, current == episode else { return [] }
            return [.terminateSelf]

        case let .relaunchFailed(episode, message):
            guard case let .relaunching(current) = phase, current == episode else { return [] }
            phase = .relaunchFailed(episode: current, message: message)
            // 재실행 실패 시 기존 프로세스에서 안내 창과 단축키 유지.
            return [.registerHotKey, .updateGuide]

        case .retryRequested:
            guard case let .relaunchFailed(current, _) = phase else { return [] }
            phase = .relaunching(episode: current)
            // 실패 처리에서 다시 등록한 단축키를 재실행 시도 직전에 해제.
            return [.updateGuide, .releaseHotKey, .launchNewInstance(episode: current)]

        case .openSettingsRequested:
            switch phase {
            case .onboarding: return [.openSettings]
            // 사용자가 설정을 열 때만 삭제한 항목의 재등록 요청.
            case .suspended: return [.requestSystemPrompt, .openSettings]
            default: return []
            }

        case .recheckRequested:
            switch phase {
            case .onboarding, .suspended:
                return [.recheckNow]
            default:
                return []
            }
        }
    }

    /// 최초 실행에서만 위치와 권한을 확인해 이동 안내·권한 대기·정상 시작으로 분기.
    private mutating func handleLaunched(
        location: AppInstallLocation,
        trusted: Bool
    ) -> [PermissionEffect] {
        guard case .idle = phase else { return [] }

        if location.isTransient {
            // 임시 사본은 TCC 요청과 폴링을 생략하고 안정된 위치로 이동하도록 안내.
            phase = .transientShell(location)
            return [.setActivationPolicy(.regular), .showGuide]
        }

        if trusted {
            phase = .running
            return [.setActivationPolicy(.accessory), .startApp, .startWatchdog]
        }

        let episode = nextEpisode()
        phase = .onboarding(episode: episode)
        return [
            .setActivationPolicy(.regular),
            .showGuide,
            .startPermissionEpisode(purpose: .initialLaunch, episode: episode),
            .requestSystemPrompt,
        ]
    }

    /// 미승인 표본이 불확실하면 창만 동결하고 상실이 확정되면 런타임 중지.
    private mutating func handleTrustVerdict(
        _ verdict: PermissionLossDetector.Verdict
    ) -> [PermissionEffect] {
        switch verdict {
        case .stable:
            guard case .uncertain = phase else { return [] }
            phase = .running
            return [.unfreezeLift]

        case .uncertain:
            guard case .running = phase else { return [] }
            phase = .uncertain
            return [.freezeLift]

        case .lost:
            switch phase {
            case .running, .uncertain:
                let episode = nextEpisode()
                phase = .suspended(episode: episode)
                return [
                    .stopWatchdog,
                    // 정상 상태에서 바로 상실로 넘어와도 스냅샷을 동결. 이미 동결된 경우에도 적용 가능.
                    .freezeLift,
                    .suspendPanelsAndStores,
                    .restoreSystemDock,
                    .setActivationPolicy(.regular),
                    .showGuide,
                    .startPermissionEpisode(purpose: .runtimeRecovery, episode: episode),
                ]
            default:
                return []
            }
        }
    }

    /// 해당 세대에서만 최초 승인 후 시작 또는 런타임 복구 수행.
    private mutating func handleGrantObserved(episode: UInt64) -> [PermissionEffect] {
        switch phase {
        case let .onboarding(current) where current == episode:
            phase = .running
            return [
                .stopPermissionEpisode,
                .closeGuide,
                .setActivationPolicy(.accessory),
                .startApp,
                .startWatchdog,
            ]

        case let .suspended(current) where current == episode:
            // AX 권한이 돌아온 뒤 조정했던 창을 복원하도록 요청.
            phase = .restoringWindows(episode: current)
            return [.stopPermissionEpisode, .updateGuide, .restoreLiftedWindows(episode: current)]

        default:
            return []
        }
    }

    private mutating func nextEpisode() -> UInt64 {
        episodeCounter &+= 1
        return episodeCounter
    }

    // MARK: - 권한 상태별 안내 표시

    /// 최초 승인과 런타임 복구의 대기·지연 안내를 구분해 화면 구성.
    static func presentation(
        phase: PermissionPhase,
        onboarding: PermissionOnboardingState
    ) -> PermissionPresentation? {
        switch phase {
        case .idle, .running, .uncertain, .terminating:
            return nil

        case let .transientShell(location):
            return .moveToApplications(location)

        case .onboarding:
            switch onboarding {
            case let .moveToApplications(location): return .moveToApplications(location)
            case .waiting, .granted: return .waiting
            case .stalled: return .stalled
            }

        case .suspended:
            switch onboarding {
            case let .moveToApplications(location): return .moveToApplications(location)
            case .waiting, .granted: return .recoveryWaiting
            case .stalled: return .recoveryStalled
            }

        case .restoringWindows:
            return .restoringWindows

        case .relaunching:
            return .relaunching

        case let .relaunchFailed(_, message):
            return .relaunchFailed(message: message)
        }
    }
}
