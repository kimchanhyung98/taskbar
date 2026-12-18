import Combine
import Foundation

struct NativeDockApplyOutcome {
    let resolvedDelay: Double
    let error: Error?
}

/// 단축키 변경 실패: 조합 검사 거절, 다른 동작과의 충돌, Carbon 등록 실패.
enum HotKeyChangeError: Error, Equatable {
    case rejected(HotKeyShortcutRejection)
    case conflictsWithTaskbarAction
    case registrationFailed
}

/// 테스트 타깃에서 Sparkle을 링크하지 않도록 프로토콜로 주입.
@MainActor
protocol UpdateControlling: AnyObject {
    var isUpdaterAvailable: Bool { get }
    var canCheckForUpdates: Bool { get }
    var pendingUpdateVersion: String? { get }
    /// 대기 중인 버전의 설치 준비가 끝나 앱 재시작 시 설치 가능한 상태.
    var isPendingUpdateReadyToInstall: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    var receivesBetaUpdates: Bool { get set }
    func checkForUpdates()
    var changes: AnyPublisher<Void, Never> { get }
}

@MainActor
final class SettingsCoordinator: ObservableObject {
    @Published private(set) var launchAtLoginState: LaunchAtLoginState
    private let store: AppSettingsStore
    private let drawerStore: DrawerStore
    private let keptAppStore: KeptAppStore?
    private let recentAppStore: RecentAppStore?
    private let launchAtLoginService: LaunchAtLoginServicing
    private let nativeDockPreferencesService: NativeDockPreferencesServicing
    private let updateService: any UpdateControlling
    private let hotKeyRegistrar: (GlobalHotKeyShortcut) -> GlobalHotKeyMonitor.RegistrationStatus
    private let startMenuHotKeyRegistrar: (GlobalHotKeyShortcut?) -> GlobalHotKeyMonitor.RegistrationStatus
    private let hotKeyRecordingChanged: (Bool) -> Void
    /// 실행 중인 AppDelegate가 주입하며 콜백은 대상을 약하게 참조.
    var layoutSessionBeginHandler: ((TaskbarLayoutKind) -> UInt64)?
    var layoutSessionEndHandler: ((UInt64?) -> Void)?
    var layoutSessionAcceptsHandler: ((UInt64, TaskbarLayoutKind) -> Bool)?
    private var updateServiceSubscription: AnyCancellable?
    private var launchRefreshGeneration: UInt64 = 0
    private var nativeDockRefreshGeneration: UInt64 = 0
    private var pendingNativeDockWrite: Task<NativeDockApplyOutcome, Never>?
    private var nativeDockStartup: Task<NativeDockApplyOutcome, Never>?
    private var needsNativeDockPermissionActivation = false
    private var previousNativeDockServices: (@MainActor () throws -> [any NativeDockPreferencesServicing])?
    private var nativeDockTermination: Task<Error?, Never>?
    private var isNativeDockSessionEnding = false
    private var canUseNativeDockPreferences = true

    @Published private(set) var dockPosition: NativeDockPosition?

    func refreshDockPosition() async {
        dockPosition = await nativeDockPreferencesService.currentPosition()
    }

    func applyDockPosition(_ position: NativeDockPosition) async -> Error? {
        guard !store.hidesNativeDock else { return CancellationError() }
        var choices = NativeDockRecommendations(
            autoHideDelay: nil,
            minimizeEffectScale: false,
            minimizeIntoAppIcon: false
        )
        choices.position = position
        let outcome = await applyNativeDock(recommendations: choices)
        await refreshDockPosition()
        return outcome.error
    }

    @Published private(set) var dockMinimizePreferences: DockMinimizePreferences?

    func refreshDockMinimizePreferences() async {
        dockMinimizePreferences = await nativeDockPreferencesService.currentMinimizePreferences()
    }

    func applyDockMinimize(effect: DockMinimizeEffect? = nil, intoApplication: Bool? = nil) async -> Error? {
        var choices = NativeDockRecommendations(
            autoHideDelay: nil,
            minimizeEffectScale: false,
            minimizeIntoAppIcon: false
        )
        choices.minimizeEffect = effect
        choices.minimizeIntoApplication = intoApplication
        let outcome = await applyNativeDock(recommendations: choices)
        await refreshDockMinimizePreferences()
        return outcome.error
    }

    @Published private(set) var isChangingActivation = false
    var activationHandler: ((Bool) async throws -> Void)?
    private var activationTask: Task<Void, Never>?

    /// 복원 중에는 재입력을 막고 완료 후 상태 확정. 중단 실패도 실행 중으로 오인하지 않도록 처리.
    func setEnabled(_ enabled: Bool, onError: @escaping (Error) -> Void = { _ in }) {
        guard !isChangingActivation, enabled != store.isEnabled, let activationHandler else { return }
        isChangingActivation = true
        if !enabled { store.setEnabled(false) }
        activationTask = Task { @MainActor in
            defer {
                isChangingActivation = false
                activationTask = nil
            }
            do {
                try await activationHandler(enabled)
                store.setEnabled(enabled)
            } catch {
                store.setEnabled(false)
                onError(error)
            }
        }
    }

    func waitForActivationChange() async { await activationTask?.value }

    /// 일시 정지 복원이 끝난 뒤 새 Dock 세션 시작. 종료·권한 복구와는 호출 경로 분리.
    func resumeNativeDockSession() async -> Error? {
        if let nativeDockTermination {
            if await nativeDockTermination.value != nil {
                self.nativeDockTermination = nil
                if let error = await finishNativeDockSession() { return error }
            }
        }
        nativeDockStartup = nil
        nativeDockTermination = nil
        isNativeDockSessionEnding = false
        let error = await startNativeDockSession()
        if error != nil { _ = await finishNativeDockSession() }
        return error
    }

    init(
        store: AppSettingsStore,
        drawerStore: DrawerStore,
        keptAppStore: KeptAppStore? = nil,
        recentAppStore: RecentAppStore? = nil,
        launchAtLoginService: LaunchAtLoginServicing,
        nativeDockPreferencesService: NativeDockPreferencesServicing,
        updateService: any UpdateControlling,
        hotKeyRegistrar: @escaping (GlobalHotKeyShortcut) -> GlobalHotKeyMonitor.RegistrationStatus,
        startMenuHotKeyRegistrar: @escaping (GlobalHotKeyShortcut?) -> GlobalHotKeyMonitor.RegistrationStatus = { _ in
            .monitorUnavailable
        },
        hotKeyRecordingChanged: @escaping (Bool) -> Void = { _ in }
    ) {
        self.store = store
        self.drawerStore = drawerStore
        self.keptAppStore = keptAppStore
        self.recentAppStore = recentAppStore
        self.launchAtLoginService = launchAtLoginService
        self.nativeDockPreferencesService = nativeDockPreferencesService
        self.updateService = updateService
        self.hotKeyRegistrar = hotKeyRegistrar
        self.startMenuHotKeyRegistrar = startMenuHotKeyRegistrar
        self.hotKeyRecordingChanged = hotKeyRecordingChanged

        launchAtLoginState = store.launchAtLogin ? .on : .off

        updateServiceSubscription = updateService.changes
            .sink { [weak self] _ in self?.objectWillChange.send() }
    }

    /// 선택 창을 열 때만 Dock을 읽고, 이미 고정된 앱과 Taskbar 자체는 설치 경로 조회에서 제외.
    func dockAppsForPinning() async -> [StartMenuApp]? {
        guard let keptAppStore, let ids = drawerStore.dockAppIDs() else { return nil }
        let candidates = ids.filter { !keptAppStore.contains($0) && !TaskbarIdentity.isAppBundleID($0) }
        return await Self.installedDockApps(candidates)
    }

    private nonisolated static func installedDockApps(_ ids: [String]) async -> [StartMenuApp] {
        ids.compactMap { StartMenuApp.installed(bundleID: $0) }
    }

    /// 선택 중 다른 화면에서 바뀐 순서를 보존하고, 확인한 목록의 순서대로 한 번만 저장.
    func pinDockApps(_ apps: [StartMenuApp], selected: Set<String>) -> Bool {
        guard let keptAppStore else { return false }
        let additions = apps.filter { selected.contains($0.bundleID) && !keptAppStore.contains($0.bundleID) }
        guard !additions.isEmpty else { return true }
        let next = keptAppStore.bundleIDs + additions.map(\.bundleID)
        guard TaskbarConfiguration.validPins(next), additions.allSatisfy(\.isStillInstalled) else { return false }
        keptAppStore.replace(with: next)
        return true
    }

    func configuration() -> TaskbarConfiguration {
        TaskbarConfiguration(store: store, startPins: drawerStore.bundleIDs, taskbarPins: keptAppStore?.bundleIDs ?? [])
    }

    func clearAppHistory() { recentAppStore?.clearHistory() }

    /// 두 단축키를 먼저 확보. 등록 실패 시 이전 조합을 복구하고 저장값은 유지.
    func importConfiguration(_ value: TaskbarConfiguration) throws {
        let value = try value.validate()
        guard !isChangingActivation else { throw HotKeyChangeError.registrationFailed }
        if store.isEnabled {
            let oldStart = store.startMenuShortcut.map(GlobalHotKeyShortcut.init(startMenu:))
            let oldEdge = store.edgeToggleShortcut.map(GlobalHotKeyShortcut.init(stored:)) ?? .edgeAutoHideMode
            let newEdge = value.taskbarShortcut.map(GlobalHotKeyShortcut.init(stored:)) ?? .edgeAutoHideMode
            let newStart = value.startMenuShortcut.map(GlobalHotKeyShortcut.init(startMenu:))
            guard startMenuHotKeyRegistrar(nil) == .registered else { throw HotKeyChangeError.registrationFailed }
            guard hotKeyRegistrar(newEdge) == .registered else {
                _ = startMenuHotKeyRegistrar(oldStart)
                throw HotKeyChangeError.registrationFailed
            }
            guard startMenuHotKeyRegistrar(newStart) == .registered else {
                _ = hotKeyRegistrar(oldEdge)
                _ = startMenuHotKeyRegistrar(oldStart)
                throw HotKeyChangeError.registrationFailed
            }
        }
        endLayoutEditing()
        store.applyConfiguration(value)
        drawerStore.replace(with: value.pinnedStartApps)
        keptAppStore?.replace(with: value.pinnedTaskbarApps)
    }

    // MARK: - 작업표시줄 높이와 창 버튼 너비 편집

    func beginTaskbarHeightEditing() -> UInt64? {
        layoutSessionBeginHandler?(.height)
    }

    func endTaskbarHeightEditing(token: UInt64?) {
        guard let token else { return }
        layoutSessionEndHandler?(token)
    }

    /// 현재 편집 토큰만 높이 변경을 허용해 이전 편집 세션의 늦은 입력 제외.
    func setTaskbarHeight(_ height: DockPanelHeight, token: UInt64? = nil) {
        if let token,
            layoutSessionAcceptsHandler?(token, .height) == false
        {
            return
        }
        guard store.dockPanelHeight != height else { return }
        store.setDockPanelHeight(height)
    }

    func beginWindowLabelWidthEditing() -> UInt64? {
        layoutSessionBeginHandler?(.labelWidth)
    }

    func endWindowLabelWidthEditing(token: UInt64?) {
        guard let token else { return }
        layoutSessionEndHandler?(token)
    }

    func endLayoutEditing() { layoutSessionEndHandler?(nil) }

    /// 현재 편집 세션의 토큰을 확인한 뒤 작업 카드 너비 반영.
    func setWindowLabelWidth(_ width: WindowLabelWidth, token: UInt64? = nil) {
        if let token, layoutSessionAcceptsHandler?(token, .labelWidth) == false { return }
        store.setWindowLabelWidth(width)
    }

    /// 취소되거나 최신 요청으로 대체된 조회 결과는 로그인 상태에 반영하지 않음.
    @discardableResult
    func refreshLaunchAtLoginState() async -> Bool {
        launchRefreshGeneration &+= 1
        let generation = launchRefreshGeneration
        let next = await launchAtLoginService.currentState()
        guard !Task.isCancelled, generation == launchRefreshGeneration else { return false }
        if launchAtLoginState != next { launchAtLoginState = next }
        return true
    }

    /// 시스템 변경 성공 후 요청값을 저장하고 실제 승인 상태를 비동기로 재확인.
    func setLaunchAtLogin(_ enabled: Bool) -> Result<Void, Error> {
        launchRefreshGeneration &+= 1
        do {
            try launchAtLoginService.setEnabled(enabled)
            store.setLaunchAtLogin(enabled)
            let optimistic: LaunchAtLoginState = enabled ? .on : .off
            if launchAtLoginState != optimistic { launchAtLoginState = optimistic }
            refreshLaunchAtLoginStateSoon()
            return .success(())
        } catch {
            if !(error is CancellationError) { TaskbarDiagnostics.record(.loginSettingFailed) }
            refreshLaunchAtLoginStateSoon()
            return .failure(error)
        }
    }

    /// 시스템 변경 직후 상태를 다시 읽되 코디네이터 수명을 연장하지 않음.
    private func refreshLaunchAtLoginStateSoon() {
        Task { @MainActor [weak self] in
            _ = await self?.refreshLaunchAtLoginState()
        }
    }

    func openLoginItemsSettings() {
        launchAtLoginService.openSystemSettings()
    }

    /// 입력 검증과 OS 등록이 모두 성공한 단축키만 설정에 저장.
    func applyEdgeToggleShortcut(_ stored: StoredHotKeyShortcut?) -> Result<Void, HotKeyChangeError> {
        guard !isChangingActivation else { return .failure(.registrationFailed) }
        let target: GlobalHotKeyShortcut
        if let stored {
            if let rejection = HotKeyShortcutValidation.validate(
                keyCode: stored.keyCode,
                carbonModifiers: stored.carbonModifiers
            ) {
                return .failure(.rejected(rejection))
            }
            target = GlobalHotKeyShortcut(stored: stored)
        } else {
            target = .edgeAutoHideMode
        }
        if let startMenu = store.startMenuShortcut,
            target.keyCode == startMenu.keyCode,
            target.carbonModifiers == startMenu.carbonModifiers
        {
            return .failure(.conflictsWithTaskbarAction)
        }
        guard !store.isEnabled || hotKeyRegistrar(target) == .registered else {
            return .failure(.registrationFailed)
        }
        store.setEdgeToggleShortcut(stored)
        return .success(())
    }

    /// 시작 메뉴 단축키는 유효한 조합만 등록하고 nil이면 등록을 해제.
    func applyStartMenuShortcut(_ stored: StoredHotKeyShortcut?) -> Result<Void, HotKeyChangeError> {
        guard !isChangingActivation else { return .failure(.registrationFailed) }
        if let stored {
            if let rejection = HotKeyShortcutValidation.validate(
                keyCode: stored.keyCode,
                carbonModifiers: stored.carbonModifiers
            ) {
                return .failure(.rejected(rejection))
            }
            let edge = store.edgeToggleShortcut.map(GlobalHotKeyShortcut.init(stored:)) ?? .edgeAutoHideMode
            if stored.keyCode == edge.keyCode, stored.carbonModifiers == edge.carbonModifiers {
                return .failure(.conflictsWithTaskbarAction)
            }
        }
        guard
            !store.isEnabled
                || startMenuHotKeyRegistrar(stored.map(GlobalHotKeyShortcut.init(startMenu:))) == .registered
        else {
            return .failure(.registrationFailed)
        }
        store.setStartMenuShortcut(stored)
        return .success(())
    }

    /// 기록 중에는 자사 전역 단축키 대신 기록 필드가 입력을 받도록 전환.
    func setHotKeyRecording(_ isRecording: Bool) {
        hotKeyRecordingChanged(isRecording)
    }

    /// 기본 단축키 등록에 성공한 뒤 테마를 적용하고 실패하면 이전 등록을 복구.
    func applyTheme(_ theme: TaskbarTheme) -> Result<Void, HotKeyChangeError> {
        guard !isChangingActivation else { return .failure(.registrationFailed) }
        if !store.isEnabled {
            store.setEdgeToggleShortcut(nil)
            store.setStartMenuShortcut(nil)
            endLayoutEditing()
            store.applyThemeDefaults(theme)
            return .success(())
        }
        let previousStart = store.startMenuShortcut.map(GlobalHotKeyShortcut.init(startMenu:))
        let previousEdge = store.edgeToggleShortcut
        let defaultEdge = GlobalHotKeyShortcut.edgeAutoHideMode
        // 시작 메뉴가 기본 키를 쓰고 있을 때만 먼저 해제한다. 다른 조합은 기본 키가 확보될 때까지 유지한다.
        let releaseStartFirst =
            previousEdge != nil && previousStart?.keyCode == defaultEdge.keyCode
            && previousStart?.carbonModifiers == defaultEdge.carbonModifiers
        if releaseStartFirst, startMenuHotKeyRegistrar(nil) != .registered {
            return .failure(.registrationFailed)
        }
        if previousEdge != nil, hotKeyRegistrar(defaultEdge) != .registered {
            if releaseStartFirst { _ = startMenuHotKeyRegistrar(previousStart) }
            return .failure(.registrationFailed)
        }
        if previousStart != nil, !releaseStartFirst, startMenuHotKeyRegistrar(nil) != .registered {
            if let previousEdge { _ = hotKeyRegistrar(GlobalHotKeyShortcut(stored: previousEdge)) }
            return .failure(.registrationFailed)
        }
        store.setEdgeToggleShortcut(nil)
        store.setStartMenuShortcut(nil)
        endLayoutEditing()
        store.applyThemeDefaults(theme)
        return .success(())
    }

    func resetTaskbarSettings() -> Result<Void, HotKeyChangeError> {
        applyTheme(store.theme).map { _ = drawerStore.restoreFromDock() }
    }

    // MARK: 시스템 Dock

    /// 복원이 끝난 뒤 읽기 전용 조회를 허용하고 최신 세대의 결과만 표시값에 반영.
    @discardableResult
    func reconcileNativeDockMirror() async -> Bool {
        if isNativeDockSessionEnding { _ = await nativeDockTermination?.value }
        guard !Task.isCancelled, pendingNativeDockWrite == nil else { return false }
        nativeDockRefreshGeneration &+= 1
        let generation = nativeDockRefreshGeneration
        let state = await nativeDockPreferencesService.currentAutohideState()
        guard !Task.isCancelled,
            pendingNativeDockWrite == nil,
            generation == nativeDockRefreshGeneration
        else { return false }
        _ = reconcileNativeDockMirror(using: state)
        return true
    }

    /// 읽기 실패 시 현재 표시값을 유지하고 실제 시스템 값을 읽었을 때만 동기화.
    @discardableResult
    private func reconcileNativeDockMirror(using state: NativeDockAutohideState?) -> Double {
        guard let state else {
            return store.nativeDockAutoHideDelay
        }
        if let target = AutoHideToggleMenuModel.reconciledStoreDelay(
            systemEnabled: state.enabled,
            systemDelay: state.delay,
            currentStoreDelay: store.nativeDockAutoHideDelay
        ) {
            store.setNativeDockAutoHideDelay(target)
        }
        return store.nativeDockAutoHideDelay
    }

    /// 이전 인스턴스 종료 후 복원 저널을 처리하고 저장된 자동 숨김 요청을 재적용.
    func startNativeDockSession(
        reapplyRequestedDelay: Bool = true,
        recovering previousServices: (@MainActor () throws -> [any NativeDockPreferencesServicing])? = nil,
        after waitForPreviousInstances: @escaping @MainActor () async throws -> Void = {}
    ) async -> Error? {
        if let nativeDockStartup { return await nativeDockStartup.value.error }
        guard !isNativeDockSessionEnding else { return CancellationError() }
        guard nativeDockPreferencesService.isAvailable else { return nil }
        if let previousServices { previousNativeDockServices = previousServices }
        needsNativeDockPermissionActivation = !reapplyRequestedDelay

        nativeDockRefreshGeneration &+= 1
        let generation = nativeDockRefreshGeneration
        let previousWrite = pendingNativeDockWrite
        // 이전 인스턴스의 복원과 저장값 동기화가 끝나기 전에는 새 Dock 쓰기 차단.
        canUseNativeDockPreferences = false
        let startup = Task {
            _ = await previousWrite?.value
            do {
                try await waitForPreviousInstances()
                var preservedExternalChanges = false
                for service in try previousNativeDockServices?() ?? [] {
                    if try await service.restoreAutohidePreferences() { preservedExternalChanges = true }
                }
                try store.refreshNativeDockRequestedDelay()
                canUseNativeDockPreferences = true
                if try await nativeDockPreferencesService.restoreAutohidePreferences() {
                    preservedExternalChanges = true
                }
                if preservedExternalChanges {
                    store.setNativeDockRequestedDelay(nil)
                }
            } catch {
                if !(error is CancellationError) { TaskbarDiagnostics.record(.nativeDockSessionStartFailed) }
                return NativeDockApplyOutcome(resolvedDelay: store.nativeDockAutoHideDelay, error: error)
            }
            // 권한 안내만 표시하는 동안에는 이전 기록을 복원하고 시스템 Dock을 계속 사용할 수 있게 함.
            guard reapplyRequestedDelay, !isNativeDockSessionEnding, let delay = store.nativeDockRequestedDelay else {
                return NativeDockApplyOutcome(resolvedDelay: store.nativeDockAutoHideDelay, error: nil)
            }
            return await writeNativeDock(
                NativeDockRecommendations(autoHideDelay: delay, minimizeEffectScale: false, minimizeIntoAppIcon: false)
            )
        }
        nativeDockStartup = startup
        pendingNativeDockWrite = startup
        let result = await startup.value
        if nativeDockRefreshGeneration == generation { pendingNativeDockWrite = nil }
        return result.error
    }

    /// 최초 권한 안내 중 보류한 숨김 요청은 복구 완료 후 한 번만 적용.
    func activateNativeDockAfterPermissionGrant() async -> Error? {
        guard let nativeDockStartup else { return nil }
        let result = await nativeDockStartup.value
        guard result.error == nil else { return result.error }
        guard needsNativeDockPermissionActivation, store.isEnabled, !isNativeDockSessionEnding else { return nil }
        needsNativeDockPermissionActivation = false
        guard let delay = store.nativeDockRequestedDelay else { return nil }
        return await applyNativeDock(target: delay).error
    }

    /// 새 쓰기를 차단하고 마지막 쓰기 완료 후 소유 중인 Dock 설정만 원래 값으로 복원.
    func finishNativeDockSession() async -> Error? {
        if let nativeDockTermination { return await nativeDockTermination.value }
        isNativeDockSessionEnding = true
        nativeDockRefreshGeneration &+= 1
        let previousWrite = pendingNativeDockWrite
        let termination = Task<Error?, Never> {
            // 이미 허용한 쓰기는 끝까지 기다린 뒤 그 결과를 포함해 복원.
            _ = await previousWrite?.value
            pendingNativeDockWrite = nil
            guard canUseNativeDockPreferences, nativeDockPreferencesService.isAvailable else { return nil }
            do {
                if try await nativeDockPreferencesService.restoreAutohidePreferences() {
                    store.setNativeDockRequestedDelay(nil)
                }
                return nil
            } catch {
                if !(error is CancellationError) { TaskbarDiagnostics.record(.nativeDockRestoreFailed) }
                return error
            }
        }
        nativeDockTermination = termination
        return await termination.value
    }

    func setNativeDockHidden(_ hidden: Bool) async -> NativeDockApplyOutcome {
        if hidden { return await applyNativeDock(target: AppSettingsStore.neverWakeDelay) }
        return await applyNativeDock(
            recommendations: .init(
                autoHideDelay: nil,
                minimizeEffectScale: false,
                minimizeIntoAppIcon: false
            ),
            restoresVisibility: true
        )
    }

    func applyNativeDock(target: Double) async -> NativeDockApplyOutcome {
        await applyNativeDock(
            recommendations: NativeDockRecommendations(
                autoHideDelay: target,
                minimizeEffectScale: false,
                minimizeIntoAppIcon: false
            )
        )
    }

    /// 동시 적용 요청을 직렬화하고 최신 요청만 진행 중 작업 참조를 해제.
    func applyNativeDock(
        recommendations: NativeDockRecommendations,
        restoresVisibility: Bool = false
    ) async -> NativeDockApplyOutcome {
        guard store.isEnabled, !isChangingActivation, !isNativeDockSessionEnding else {
            return NativeDockApplyOutcome(resolvedDelay: store.nativeDockAutoHideDelay, error: CancellationError())
        }
        guard nativeDockPreferencesService.isAvailable else {
            return NativeDockApplyOutcome(
                resolvedDelay: store.nativeDockAutoHideDelay,
                error: NativeDockPreferencesError.sandboxed
            )
        }

        // 상태 메뉴와 설정 창에서 보낸 요청은 시스템 값 확인·쓰기를 한 번씩 순서대로 실행.
        nativeDockRefreshGeneration &+= 1
        let generation = nativeDockRefreshGeneration
        let previousWrite = pendingNativeDockWrite
        let write = Task {
            _ = await previousWrite?.value
            guard canUseNativeDockPreferences else {
                return NativeDockApplyOutcome(resolvedDelay: store.nativeDockAutoHideDelay, error: CancellationError())
            }
            if restoresVisibility {
                do {
                    _ = try await nativeDockPreferencesService.restoreAutohidePreferences()
                    store.setNativeDockRequestedDelay(nil)
                    let state = await nativeDockPreferencesService.currentAutohideState()
                    let resolved = reconcileNativeDockMirror(using: state)
                    return NativeDockApplyOutcome(resolvedDelay: resolved, error: nil)
                } catch {
                    if !(error is CancellationError) { TaskbarDiagnostics.record(.nativeDockRestoreFailed) }
                    return NativeDockApplyOutcome(resolvedDelay: store.nativeDockAutoHideDelay, error: error)
                }
            }
            return await writeNativeDock(recommendations)
        }
        pendingNativeDockWrite = write
        let result = await write.value
        if nativeDockRefreshGeneration == generation { pendingNativeDockWrite = nil }
        return result
    }

    /// 적용 전후 시스템 상태를 읽어 표시값을 확정하고 성공한 요청만 재적용용으로 저장.
    private func writeNativeDock(_ recommendations: NativeDockRecommendations) async -> NativeDockApplyOutcome {
        var previous: Double?
        if recommendations.autoHideDelay != nil {
            let previousState = await nativeDockPreferencesService.currentAutohideState()
            previous = reconcileNativeDockMirror(using: previousState)
        }

        var writeError: Error?
        do {
            try await nativeDockPreferencesService.apply(recommendations: recommendations)
        } catch {
            if !(error is CancellationError) { TaskbarDiagnostics.record(.nativeDockApplyFailed) }
            writeError = error
        }

        guard let target = recommendations.autoHideDelay, let previous else {
            return NativeDockApplyOutcome(resolvedDelay: store.nativeDockAutoHideDelay, error: writeError)
        }

        let readback = await nativeDockPreferencesService.currentAutohideState()
        let resolved = AutoHideToggleMenuModel.resolvedStoreDelay(
            writeSucceeded: writeError == nil,
            systemState: readback,
            target: target,
            previous: previous
        )
        store.setNativeDockAutoHideDelay(resolved)
        if writeError == nil { store.setNativeDockRequestedDelay(target) }
        return NativeDockApplyOutcome(resolvedDelay: resolved, error: writeError)
    }

    func openNativeDockSettings() -> Bool {
        nativeDockPreferencesService.openSystemSettings()
    }

    var versionTitle: String? {
        let info = Bundle.main.infoDictionary
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        return BuildProvenance.versionTitle(
            version: info?["TaskbarReleaseVersion"] as? String ?? info?["CFBundleShortVersionString"] as? String,
            build: info?["CFBundleVersion"] as? String,
            isDebugBuild: isDebugBuild,
            bundlePath: Bundle.main.bundleURL.path,
            releaseChannel: info?["TaskbarReleaseChannel"] as? String
        )
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        updateService.checkForUpdates()
    }

    var isUpdaterAvailable: Bool { updateService.isUpdaterAvailable }

    var canCheckForUpdates: Bool {
        updateService.canCheckForUpdates
    }

    var pendingUpdateVersion: String? {
        updateService.pendingUpdateVersion
    }

    var isPendingUpdateReadyToInstall: Bool {
        updateService.isPendingUpdateReadyToInstall
    }

    var automaticallyDownloadsUpdates: Bool {
        get { updateService.automaticallyDownloadsUpdates }
        set {
            objectWillChange.send()
            updateService.automaticallyDownloadsUpdates = newValue
        }
    }

    var automaticallyChecksForUpdates: Bool {
        get { updateService.automaticallyChecksForUpdates }
        set {
            // 계산 속성은 자동 발행하지 않으므로 실제 설정 변경과 함께 체크 표시 갱신 요청.
            objectWillChange.send()
            updateService.automaticallyChecksForUpdates = newValue
        }
    }

    var receivesBetaUpdates: Bool {
        get { updateService.receivesBetaUpdates }
        set {
            objectWillChange.send()
            updateService.receivesBetaUpdates = newValue
        }
    }

}
