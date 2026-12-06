import Combine
import Foundation

/// 한 번의 권한 승인 과정을 폴링하고 승인 콜백을 한 번만 전달.
/// 최초 안내와 복구에는 각각 새 모델 필요. 시스템 요청과 승인 통지는 모델 수명 동안 각 한 번.
@MainActor
final class AccessibilityPermissionModel: ObservableObject {
    static let pollInterval: TimeInterval = 1
    nonisolated static let defaultStallInterval: TimeInterval = 8

    @Published private(set) var state: PermissionOnboardingState

    /// 一次性回调。触发后立即置 nil，避免排队的定时器再喂一次。
    var onGranted: (() -> Void)?
    var onTrustStatusChanged: ((Bool) -> Void)?

    private let permissionService: PermissionService
    private let installLocation: AppInstallLocation
    private let now: () -> TimeInterval
    private let stallAfter: TimeInterval
    private var pollingStartedAt: TimeInterval?
    private var timer: Timer?
    private var pendingCheck: Task<Void, Never>?
    private var isStopped = false
    private var didRequestPrompt = false
    private var lastObservedTrust: Bool

    init(
        permissionService: PermissionService = PermissionService(),
        installLocation: AppInstallLocation,
        initialTrusted: Bool = false,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        stallAfter: TimeInterval = AccessibilityPermissionModel.defaultStallInterval
    ) {
        self.permissionService = permissionService
        self.installLocation = installLocation
        self.now = now
        self.stallAfter = stallAfter
        self.lastObservedTrust = initialTrusted
        self.state = .initial(installLocation: installLocation, isTrusted: initialTrusted)
    }

    func startPolling() {
        // 临时副本待在那个位置永远拿不到有效授权，轮询没有意义。
        guard installLocation.allowsAccessibilityPrompt, !isStopped else { return }
        if pollingStartedAt == nil { pollingStartedAt = now() }
        checkNow()
        guard state != .granted, timer == nil else { return }

        // `.common` 模式：菜单跟踪 / 模态期间也要继续走，否则用户开完开关切回来没反应。
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkNow() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 弹一次系统原生请求框。临时位置一次都不弹。
    func requestSystemPromptIfNeeded() {
        guard installLocation.allowsAccessibilityPrompt,
            !isStopped,
            state != .granted,
            !didRequestPrompt
        else { return }
        didRequestPrompt = true
        permissionService.requestAccessibilityPermission()
    }

    func applicationDidBecomeActive() {
        checkNow()
    }

    @discardableResult
    func checkNow() -> Task<Void, Never>? {
        guard installLocation.allowsAccessibilityPrompt, !isStopped else { return nil }
        if let pendingCheck { return pendingCheck }
        if pollingStartedAt == nil { pollingStartedAt = now() }
        let task = Task { [weak self, permissionService] in
            guard !Task.isCancelled else { return }
            let trusted = await permissionService.queryTrust()
            guard !Task.isCancelled, let self else { return }
            self.pendingCheck = nil
            self.applyTrust(trusted)
        }
        pendingCheck = task
        return task
    }

    private func applyTrust(_ trusted: Bool) {
        if trusted != lastObservedTrust {
            lastObservedTrust = trusted
            onTrustStatusChanged?(trusted)
        }

        let elapsed = max(0, now() - (pollingStartedAt ?? now()))
        state = state.updated(isTrusted: trusted, elapsed: elapsed, stallAfter: stallAfter)
        guard state == .granted else { return }

        stop()
        let callback = onGranted
        onGranted = nil
        callback?()
    }

    func stop() {
        isStopped = true
        pendingCheck?.cancel()
        pendingCheck = nil
        timer?.invalidate()
        timer = nil
    }
}
