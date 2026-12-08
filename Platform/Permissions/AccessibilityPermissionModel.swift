import Combine
import Foundation

/// 한 번의 권한 승인 과정을 폴링하고 승인 콜백을 한 번만 전달.
/// 최초 안내와 복구에는 각각 새 모델 필요. 시스템 요청과 승인 통지는 모델 수명 동안 각 한 번.
@MainActor
final class AccessibilityPermissionModel: ObservableObject {
    static let pollInterval: TimeInterval = 1
    nonisolated static let defaultStallInterval: TimeInterval = 8

    @Published private(set) var state: PermissionOnboardingState

    /// 실행 직전 해제해 대기 중인 타이머가 승인 결과를 다시 전달하지 않도록 처리.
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

    /// 최초 상태를 즉시 확인한 뒤 권한이 없는 안정된 위치에서만 1초 주기 감시 시작.
    func startPolling() {
        // 임시 사본은 설치 위치 이동 전까지 승인 대기 생략.
        guard installLocation.allowsAccessibilityPrompt, !isStopped else { return }
        if pollingStartedAt == nil { pollingStartedAt = now() }
        checkNow()
        guard state != .granted, timer == nil else { return }

        // 메뉴 추적·모달 UI에서도 권한 변경을 감지하도록 common 모드에 타이머 등록.
        let timer = Timer(timeInterval: Self.pollInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkNow() }
        }
        timer.tolerance = 0.1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// 안정된 설치 위치에서 미승인 상태일 때 시스템 안내를 한 번만 요청.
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

    /// 조회 중 들어온 타이머·활성화·버튼 요청은 같은 작업을 공유.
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

    /// 현재 안내에서 받은 승인만 한 번 전달.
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
