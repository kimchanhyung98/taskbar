import AppKit
import Combine
import OSLog
import Sparkle

/// 상태 메뉴와 설정 화면이 공유하는 Sparkle 업데이터. 자동 확인·다운로드 설정은 Sparkle에서 소유.
/// Dock 아이콘이 없는 앱의 자동 알림은 버전별 한 번만 전면 표시하고 이후에는 메뉴 배지 유지.
/// 같은 버전의 재확인은 UI만 숨기지 않고 세션을 종료해 다음 예약 확인이 계속되도록 처리.
/// 자동 다운로드는 종료 시 설치됨. 즉시 설치 블록은 받지 않고 주기 종료 후 한 번 더 확인해 안내 표시.
/// 다운로드된 업데이트의 반복 자동 확인은 차단하되 사용자 확인은 항상 허용.
@MainActor
final class SparkleUpdateService: NSObject, ObservableObject, UpdateControlling {
    /// 확인·다운로드 중에는 false. 두 화면의 업데이트 확인 버튼이 공유하는 실행 가능 상태.
    @Published private(set) var canCheckForUpdates = false
    var isUpdaterAvailable: Bool { controller != nil }

    /// 발견한 대기 버전. 창을 보거나 닫은 사실만으로 제거하지 않고 설치·건너뛰기·업데이트 없음에서 해제.
    @Published private(set) var pendingUpdateVersion: String?

    /// 설치 준비가 끝난 .installing 단계에서만 true. 관리자 암호가 필요한 .downloaded 단계는 제외.
    @Published private(set) var isPendingUpdateReadyToInstall = false

    /// .downloaded 또는 .installing 단계 표시. 피드 없이 같은 창을 다시 여는 자동 확인을 차단할 때 사용.
    private var isPendingUpdateDownloaded = false

    #if DEBUG
    private let feedURL: URL? = nil
    #else
    private let feedURL = UpdateFeedConfiguration.feedURL(in: Bundle.main.infoDictionary ?? [:])
    #endif

    private var controller: SPUStandardUpdaterController?
    private var canCheckObservation: NSKeyValueObservation?
    private let channelPreferences: UpdateChannelPreferences

    init(defaults: UserDefaults = .standard) {
        channelPreferences = UpdateChannelPreferences(defaults: defaults)
        super.init()
    }

    /// 이번 실행에서 전면 안내한 버전. 디스크에 저장하지 않으므로 앱 재실행 시 다시 안내 가능.
    private var announcedVersion: String?

    /// 자동 다운로드 준비가 끝나면 현재 주기 종료 뒤 업데이트 창을 한 번 표시하도록 예약.
    private var showsPreparedUpdateAfterCycle = false

    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "update")

    /// 같은 버전의 조용한 재확인 세션을 종료하는 오류 도메인. 중단된 확인마다 Sparkle 로그에 기록.
    private static let quietAbortErrorDomain = "\(TaskbarIdentity.bundleID).update"

    /// Sparkle의 자동 확인 설정을 직접 사용. AppSettingsStore에 별도 사본을 저장하지 않음.
    var automaticallyChecksForUpdates: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    /// 백그라운드 다운로드와 종료 시 설치 설정. 초기값은 SUAutomaticallyUpdate, 이후 저장은 Sparkle 소유.
    var automaticallyDownloadsUpdates: Bool {
        get { controller?.updater.automaticallyDownloadsUpdates ?? false }
        set { controller?.updater.automaticallyDownloadsUpdates = newValue }
    }

    /// 새 확인부터 채널 선택을 적용. 이미 받은 업데이트의 다운로드·설치는 취소하지 않음.
    var receivesBetaUpdates: Bool {
        get { channelPreferences.receivesBetaUpdates }
        set {
            guard newValue != receivesBetaUpdates else { return }
            objectWillChange.send()
            channelPreferences.receivesBetaUpdates = newValue
            if let updater = controller?.updater, updater.automaticallyChecksForUpdates {
                updater.resetUpdateCycle()
            }
        }
    }

    /// Sparkle의 구체 타입을 노출하지 않고 코디네이터에 상태 변경만 전달.
    var changes: AnyPublisher<Void, Never> {
        objectWillChange.map { _ in () }.eraseToAnyPublisher()
    }

    /// 유효한 피드가 있는 정상 실행에서 한 번 시작. 임시 DMG 복사본에서는 호출하지 않음.
    func start() {
        guard feedURL != nil, controller == nil else { return }
        // 설치·건너뛰기·업데이트 없음 콜백을 받아 대기 버전 표시의 해제 시점 관리.
        let controller = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: self,
            userDriverDelegate: self
        )
        self.controller = controller

        // Sparkle KVO를 두 화면에서 관찰할 수 있는 Published 상태로 연결.
        canCheckForUpdates = controller.updater.canCheckForUpdates
        canCheckObservation = controller.updater.observe(
            \.canCheckForUpdates,
            options: [.initial, .new]
        ) { [weak self] _, change in
            // Sendable 콜백에서는 제공된 Bool만 사용하고 메인 액터의 updater를 다시 읽지 않음.
            guard let value = change.newValue else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.canCheckForUpdates = value
            }
        }
    }

    /// 사용자 확인은 Sparkle 기본 UI로 처리. 창을 다시 열어도 대기 버전 표시는 유지.
    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        controller?.checkForUpdates(nil)
    }
}

extension SparkleUpdateService: SPUStandardUserDriverDelegate {
    /// 예약 업데이트의 표시 시점을 직접 관리하도록 gentle reminders 활성화.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }

    /// 자동 확인의 새 버전은 최초 한 번 앱을 활성화. 사용자 확인의 전면 표시는 Sparkle에 위임.
    /// 같은 버전의 자동 재확인은 shouldProceedWithUpdate에서 먼저 중단되므로 여기까지 도달하지 않음.
    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        let userInitiated = state.userInitiated
        let version = update.displayVersionString
        let isDownloaded = state.stage != .notDownloaded
        let isReady = state.stage == .installing
        Task { @MainActor [weak self] in
            guard let self else { return }
            // 창 표시 여부와 관계없이 메뉴에서 대기 버전과 다운로드 상태를 확인할 수 있도록 유지.
            self.pendingUpdateVersion = version
            if isDownloaded { self.isPendingUpdateDownloaded = true }
            if isReady { self.isPendingUpdateReadyToInstall = true }
            // 중요 업데이트 등으로 이미 창을 표시하면 다운로드 주기 뒤의 추가 확인 예약 취소.
            self.showsPreparedUpdateAfterCycle = false
            switch ScheduledUpdatePresentation.decide(
                version: version,
                userInitiated: userInitiated,
                announcedVersion: self.announcedVersion
            ) {
            case .announce:
                self.announcedVersion = version
                NSApp.activate(ignoringOtherApps: true)
            case .remindQuietly, .deferToSparkle:
                // 조용한 재확인은 앞 단계에서 중단되며 사용자 요청 창은 Sparkle이 직접 전면 표시.
                break
            }
        }
    }
}

extension SparkleUpdateService: SPUUpdaterDelegate {
    func allowedChannels(for updater: SPUUpdater) -> Set<String> {
        channelPreferences.allowedChannels
    }

    /// 이미 안내한 버전의 자동 확인만 오류로 중단해 UI 없이 세션 종료와 다음 예약 확인을 허용.
    /// 업데이트 없음 콜백과 다른 경로이므로 메뉴 배지는 유지하며 사용자 확인은 계속 진행.
    func updater(
        _ updater: SPUUpdater,
        shouldProceedWithUpdate updateItem: SUAppcastItem,
        updateCheck: SPUUpdateCheck
    ) throws {
        let version = updateItem.displayVersionString
        let outcome = ScheduledUpdatePresentation.decide(
            version: version,
            userInitiated: updateCheck == .updates,
            announcedVersion: announcedVersion
        )
        guard outcome == .remindQuietly else { return }
        // 일시적인 상태 변경으로 배지가 지워졌더라도 현재 대기 버전을 다시 표시.
        pendingUpdateVersion = version
        throw NSError(
            domain: Self.quietAbortErrorDomain,
            code: 1,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Update \(version) was already announced in this run; the menu-bar badge carries the reminder."
            ]
        )
    }

    /// 다운로드된 버전의 반복 자동 확인 차단. 대기 설치 프로그램은 피드 대신 기존 창을 다시 열기 때문.
    /// 설치 대기는 주 단위, 관리자 암호 대기는 매 확인마다 반복될 수 있으므로 세션 시작 전에 중단.
    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        let readyVersion = isPendingUpdateDownloaded ? pendingUpdateVersion : nil
        guard
            !ScheduledUpdatePresentation.allowsCheck(
                userInitiated: updateCheck == .updates,
                readyVersion: readyVersion,
                announcedVersion: announcedVersion
            )
        else { return }
        throw NSError(
            domain: Self.quietAbortErrorDomain,
            code: 2,
            userInfo: [
                NSLocalizedDescriptionKey:
                    "Update \(readyVersion ?? "") is downloaded and was already shown; the menu row brings it back."
            ]
        )
    }

    /// 자동 다운로드가 완료되면 종료 시 설치 상태를 기록하고 즉시 설치 블록은 받지 않음.
    func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        logger.info("update \(version, privacy: .public) downloaded; installs on quit")
        pendingUpdateVersion = version
        isPendingUpdateDownloaded = true
        isPendingUpdateReadyToInstall = true
        showsPreparedUpdateAfterCycle = announcedVersion != version
        return false
    }

    /// 주기가 끝나면 준비된 업데이트를 표시할 추가 확인 시작. 다음 예약은 추가 확인 종료 후 설정.
    func updater(
        _ updater: SPUUpdater,
        didFinishUpdateCycleFor updateCheck: SPUUpdateCheck,
        error: (any Error)?
    ) {
        guard showsPreparedUpdateAfterCycle else { return }
        showsPreparedUpdateAfterCycle = false
        // 백그라운드 확인 API 자체는 자동 확인 설정을 무시하므로 호출 전에 사용자 설정 확인.
        guard updater.automaticallyChecksForUpdates else { return }
        updater.checkForUpdatesInBackground()
    }

    /// 예약 확인의 다음 실행 시간을 기록해 자동 업데이트가 중단됐는지 진단 가능하도록 유지.
    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        logger.info("next scheduled update check in \(Int(delay), privacy: .public)s")
    }

    /// 배포 번들에서 검증한 피드만 사용.
    func feedURLString(for updater: SPUUpdater) -> String? {
        feedURL?.absoluteString
    }

    /// 설치·건너뛰기에서만 대기 표시 해제. 나중에 선택은 메뉴 배지와 다운로드 상태 유지.
    func updater(
        _ updater: SPUUpdater,
        userDidMake choice: SPUUserUpdateChoice,
        forUpdate updateItem: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        switch choice {
        case .install, .skip:
            pendingUpdateVersion = nil
            isPendingUpdateDownloaded = false
            isPendingUpdateReadyToInstall = false
        case .dismiss:
            break
        @unknown default:
            break
        }
    }

    /// 후속 확인에서 업데이트가 없으면 대기 버전과 다운로드·설치 준비 상태를 함께 해제.
    func updaterDidNotFindUpdate(_ updater: SPUUpdater) {
        pendingUpdateVersion = nil
        isPendingUpdateDownloaded = false
        isPendingUpdateReadyToInstall = false
    }
}
