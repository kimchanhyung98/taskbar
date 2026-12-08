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

/// 更新器的注入口。
///
/// ⚠️ **这个协议存在的理由是让 Sparkle 不进测试 target。** `SettingsCoordinator.swift`
/// 同时编进 App 和测试两个 target，而 `SparkleUpdateService` 要 `import Sparkle`；
/// 테스트 타깃에서 Sparkle을 링크하지 않도록 프로토콜로 주입.
@MainActor
protocol UpdateControlling: AnyObject {
    var isUpdaterAvailable: Bool { get }
    /// 现在能不能发起检查（正在检查 / 正在下载时为 false）。
    var canCheckForUpdates: Bool { get }
    /// 定时检查发现的、还等着用户处理的版本号（`nil` = 没有）。状态栏用它显示提示。
    var pendingUpdateVersion: String? { get }
    /// `pendingUpdateVersion` is downloaded and installs on relaunch.
    var isPendingUpdateReadyToInstall: Bool { get }
    var automaticallyChecksForUpdates: Bool { get set }
    var automaticallyDownloadsUpdates: Bool { get set }
    func checkForUpdates()
    /// 上面那些值变了就发一下，供上层转给界面。
    var changes: AnyPublisher<Void, Never> { get }
}

/// 状态栏菜单与设置窗口**共用**的动作层。
///
/// 职责刻意收窄到「会写到本 App 之外」的三件事：登录项、系统 Dock、检查更新。
/// Taskbar自己的本地开关（中转站 / 悬停 / 避让 / 任务条大小 / 唤醒延迟）不经这里——
/// 它们是即时生效的本地值，两套界面直接观察同一个 `AppSettingsStore` 就不会脱节。
@MainActor
final class SettingsCoordinator: ObservableObject {
    /// 最近一次系统读取或本 App 成功写入的结果。系统 I/O 在服务的专用队列执行，
    /// 菜单与设置窗口先显示这份缓存，再异步刷新。
    @Published private(set) var launchAtLoginState: LaunchAtLoginState
    private let store: AppSettingsStore
    private let drawerStore: DrawerStore
    private let keptAppStore: KeptAppStore?
    private let recentAppStore: RecentAppStore?
    private let launchAtLoginService: LaunchAtLoginServicing
    private let nativeDockPreferencesService: NativeDockPreferencesServicing
    /// 更新走 Sparkle。**在飞守卫也归它**（`canCheckForUpdates`），所以这里不再自备一个——
    /// 原来那套 `UpdateCheckMenuState` 存在的理由是两套界面各有一个入口、各自守卫会发两次
    /// 请求；现在两套界面都问同一个 `SparkleUpdateService`，理由自动满足。
    private let updateService: any UpdateControlling
    /// 改键时的真实注册入口（AppDelegate 手里的 `GlobalHotKeyMonitor.update(shortcut:)`）。
    /// 闭包注入：monitor 归 AppDelegate 持有，临时副本（DMG）根本没有它。
    private let hotKeyRegistrar: (GlobalHotKeyShortcut) -> GlobalHotKeyMonitor.RegistrationStatus
    private let startMenuHotKeyRegistrar: (GlobalHotKeyShortcut?) -> GlobalHotKeyMonitor.RegistrationStatus
    private let hotKeyRecordingChanged: (Bool) -> Void
    /// Injected by AppDelegate while the taskbar runs; both callbacks capture it weakly.
    var layoutSessionBeginHandler: ((TaskbarLayoutKind) -> UInt64)?
    var layoutSessionEndHandler: ((UInt64?) -> Void)?
    var layoutSessionAcceptsHandler: ((UInt64, TaskbarLayoutKind) -> Bool)?
    private var updateServiceSubscription: AnyCancellable?
    private var launchRefreshGeneration: UInt64 = 0
    private var nativeDockRefreshGeneration: UInt64 = 0
    private var pendingNativeDockWrite: Task<NativeDockApplyOutcome, Never>?
    private var nativeDockStartup: Task<NativeDockApplyOutcome, Never>?
    private var nativeDockTermination: Task<Error?, Never>?
    private var isNativeDockSessionEnding = false
    private var canUseNativeDockPreferences = true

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
        // **镜像只作首帧种子，不是真值来源。** `SMAppService.mainApp.status` 是 XPC，
        // 放在 init 里同步读会把开销带进每一次界面构造；而每个展示入口（菜单 `menuWillOpen`、
        // 设置窗口 `present()`、`applicationDidBecomeActive`）都会立刻异步刷新，
        // 所以这里读本地镜像只是让第一帧有东西显示。
        //
        // 代价说清楚：用户在系统设置里改过登录项、而本 App 那时没运行的话，首帧勾选可能是错的
        // （`.requiresApproval` 也会先显示成 `.on`），一个刷新周期内自愈。**绝不能**因此
        // 把镜像当成长期真值——`launchAtLoginState` 的写入口只有 `refreshLaunchAtLoginState`
        // 与写成功后的乐观更新两处。
        launchAtLoginState = store.launchAtLogin ? .on : .off

        // `canCheckForUpdates` 住在 `SparkleUpdateService` 里，但两套界面观察的是本对象。
        // 把它的变更转发上来，调用方就不用同时盯两个 ObservableObject。
        // （这条通道只喂状态栏菜单和设置窗口，不碰任务条的渲染链路。）
        updateServiceSubscription = updateService.changes
            .sink { [weak self] _ in self?.objectWillChange.send() }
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

    // MARK: Taskbar height

    func beginTaskbarHeightEditing() -> UInt64? {
        layoutSessionBeginHandler?(.height)
    }

    func endTaskbarHeightEditing(token: UInt64?) {
        guard let token else { return }
        layoutSessionEndHandler?(token)
    }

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

    func setWindowLabelWidth(_ width: WindowLabelWidth, token: UInt64? = nil) {
        if let token, layoutSessionAcceptsHandler?(token, .labelWidth) == false { return }
        store.setWindowLabelWidth(width)
    }

    // MARK: 登录项

    /// 返回 false 表示结果已经过期或任务被取消，调用方不得用它刷新在屏 UI。
    @discardableResult
    func refreshLaunchAtLoginState() async -> Bool {
        launchRefreshGeneration &+= 1
        let generation = launchRefreshGeneration
        let next = await launchAtLoginService.currentState()
        guard !Task.isCancelled, generation == launchRefreshGeneration else { return false }
        if launchAtLoginState != next { launchAtLoginState = next }
        return true
    }

    /// 只有**写成功**才更新本地镜像：镜像存在的意义是「我们以为的状态」，
    /// 写失败时系统那边没变，镜像跟着变会让下次展示说谎。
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

    private func refreshLaunchAtLoginStateSoon() {
        Task { @MainActor [weak self] in
            _ = await self?.refreshLaunchAtLoginState()
        }
    }

    func openLoginItemsSettings() {
        launchAtLoginService.openSystemSettings()
    }

    // MARK: 显隐快捷键

    /// 改键的唯一入口：先纯校验（`HotKeyShortcutValidation`），再真实注册，
    /// **注册成功才落盘**——反过来会让存的键和实际生效的键分家。
    /// `nil` = 恢复默认 ⌥⇧⌘D。注册失败时 `GlobalHotKeyMonitor.update` 已自行回退旧键，
    /// 这里不用善后，只把失败报给界面。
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
        after waitForPreviousInstances: @escaping @MainActor () async throws -> Void = {}
    ) async -> Error? {
        if let nativeDockStartup { return await nativeDockStartup.value.error }
        guard !isNativeDockSessionEnding else { return CancellationError() }
        guard nativeDockPreferencesService.isAvailable else { return nil }

        nativeDockRefreshGeneration &+= 1
        let generation = nativeDockRefreshGeneration
        let previousWrite = pendingNativeDockWrite
        // 이전 인스턴스의 복원과 저장값 동기화가 끝나기 전에는 새 Dock 쓰기 차단.
        canUseNativeDockPreferences = false
        let startup = Task {
            _ = await previousWrite?.value
            do {
                try await waitForPreviousInstances()
                try store.refreshNativeDockRequestedDelay()
                canUseNativeDockPreferences = true
                if try await nativeDockPreferencesService.restoreAutohidePreferences() {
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
    func applyNativeDock(recommendations: NativeDockRecommendations) async -> NativeDockApplyOutcome {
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

    // MARK: 检查更新

    /// 版本行同时给菜单和设置窗口用。发布后主线不 bump 版本号，光看数字分不出开发构建和
    /// 用户装的包，所以把来源一并显示出来（判定在纯 `BuildProvenance` 里，有单测）。
    var versionTitle: String? {
        let info = Bundle.main.infoDictionary
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        return BuildProvenance.versionTitle(
            version: info?["CFBundleShortVersionString"] as? String,
            build: info?["CFBundleVersion"] as? String,
            isDebugBuild: isDebugBuild,
            bundlePath: Bundle.main.bundleURL.path
        )
    }

    /// 用户主动检查更新。**结果界面完全由 Sparkle 自己出**（有新版 / 已是最新 / 查不到），
    /// 所以这里既不返回文案也不需要 alert——原来那份 `UpdateCheckAlertContent` 连同
    /// 「去官网手动下载」的措辞一起删掉了，因为现在真的不用手动下载了。
    func checkForUpdates() {
        updateService.checkForUpdates()
    }

    /// 两套界面的「检查更新」按钮共用的可用态。
    var isUpdaterAvailable: Bool { updateService.isUpdaterAvailable }

    var canCheckForUpdates: Bool {
        updateService.canCheckForUpdates
    }

    /// 定时检查发现的、还等着用户处理的版本号。状态栏据此点亮图标上的小圆点，
    /// 并把「检查更新…」那行换成「安装 X.Y.Z…」。
    var pendingUpdateVersion: String? {
        updateService.pendingUpdateVersion
    }

    var isPendingUpdateReadyToInstall: Bool {
        updateService.isPendingUpdateReadyToInstall
    }

    /// The 「自动下载并安装更新」 checkbox; same no-mirror rule as `automaticallyChecksForUpdates`.
    var automaticallyDownloadsUpdates: Bool {
        get { updateService.automaticallyDownloadsUpdates }
        set {
            objectWillChange.send()
            updateService.automaticallyDownloadsUpdates = newValue
        }
    }

    /// 设置窗口那个「自动检查更新」勾选项。
    ///
    /// 真值存在 Sparkle 那边，**不在 `AppSettingsStore` 里另存镜像**：两份状态必然漂，
    /// 而且 Sparkle 自己也会写这个偏好。
    var automaticallyChecksForUpdates: Bool {
        get { updateService.automaticallyChecksForUpdates }
        set {
            // A pass-through computed property publishes nothing on its own: without this the
            // checkbox keeps its old look while the real value has already flipped.
            objectWillChange.send()
            updateService.automaticallyChecksForUpdates = newValue
        }
    }

}
