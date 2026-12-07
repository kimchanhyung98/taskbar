import AppKit
import Foundation
import os

/// 시작 메뉴와 고정 앱이 공유하는 실행 세션. 창이 생기거나 프로세스 상태가 확정되면 해제.
@MainActor
final class AppLaunchController {
    private let snapshot: () -> DockSnapshot
    private let onLaunchingChanged: (Set<String>) -> Void
    private let launchLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "Launch")
    private static let launchTraceEnabled = DebugSwitch.launchTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    private static let launchPolicyRecheckDeadlines: [TimeInterval] = [1.5, 3.0, 5.0]

    init(snapshot: @escaping () -> DockSnapshot, onLaunchingChanged: @escaping (Set<String>) -> Void) {
        self.snapshot = snapshot
        self.onLaunchingChanged = onLaunchingChanged
    }

    deinit {
        for entry in launchSessions.currentEntries {
            entry.value.policyRecheckTask?.cancel()
            entry.value.timeoutTask?.cancel()
        }
    }

    private struct LaunchProcessIdentity: Equatable {
        let pid: pid_t
        let startTimeSec: Int64
        let startTimeUsec: Int64
    }

    private struct LaunchWindowIdentity: Hashable {
        let chipID: String
        let pid: pid_t
        let startTimeSec: Int64
        let startTimeUsec: Int64
    }

    private struct LaunchSession {
        let bundleID: String
        let token: UInt64
        let startedAt: TimeInterval
        let baselineRealWindows: Set<LaunchWindowIdentity>
        let bundleDeclaresNoWindow: Bool
        var app: NSRunningApplication?
        var processIdentity: LaunchProcessIdentity?
        var openFailed = false
        var policyRecheckTask: Task<Void, Never>?
        var timeoutTask: Task<Void, Never>?
        var lastTraceClassification: String?
    }

    private var launchSessions = LaunchSessionTokenRegistry<LaunchSession>()
    /// 같은 번들의 실행 요청이 진행 중이거나 앱 경로를 찾을 수 없으면 false 반환.
    @discardableResult
    func beginLaunch(_ bundleID: String, preferredURL: URL?) -> Bool {
        guard !bundleID.isEmpty,
            let launchTarget = Self.resolveLaunchTarget(bundleID: bundleID, preferredURL: preferredURL)
        else {
            launchLogger.warning("launch rejected: app URL missing bundleID=\(bundleID, privacy: .public)")
            traceLaunch("REJECT bid=\(bundleID) reason=no-app-url")
            return false
        }

        let declaresNoWindow = launchTarget.declaresNoWindow
        // 이미 실행이 끝난 창 없는 앱은 매번 1.5초 동안 클릭을 잠그지 않고 다시 열기만 전달.
        if launchSessions.entry(for: bundleID) == nil,
            let running = Self.settledNonRegularProcess(
                bundleID: bundleID,
                bundleDeclaresNoWindow: declaresNoWindow
            )
        {
            traceLaunch(
                "REOPEN bid=\(bundleID) pid=\(running.processIdentifier) "
                    + "policy=\(Self.activationPolicyText(running.activationPolicy)) "
                    + "target=\(Self.traceValue(AppLaunchTargetDecision.canonicalPath(launchTarget.url))) "
                    + "reason=running-non-regular"
            )
            NSWorkspace.shared.openApplication(
                at: launchTarget.url,
                configuration: AppLaunchOpenConfiguration.make(),
                completionHandler: nil
            )
            return true
        }

        // 요청 전의 실제 창과 프로세스 세대를 기준으로 새 창의 출현 구분.
        let startedAt = ProcessInfo.processInfo.systemUptime
        let baseline = realWindowIdentities(in: snapshot(), bundleID: bundleID)
        guard
            let token = launchSessions.begin(
                bundleID: bundleID,
                makeValue: { token in
                    LaunchSession(
                        bundleID: bundleID,
                        token: token,
                        startedAt: startedAt,
                        baselineRealWindows: baseline,
                        bundleDeclaresNoWindow: declaresNoWindow
                    )
                }
            )
        else {
            traceLaunch("REJECT bid=\(bundleID) reason=session-active")
            return false
        }

        let appURL = launchTarget.url
        let targetPath = AppLaunchTargetDecision.canonicalPath(appURL)
        let configuration = AppLaunchOpenConfiguration.make()
        let createsNewApplicationInstance = configuration.createsNewApplicationInstance
        let allowsRunningApplicationSubstitution = configuration.allowsRunningApplicationSubstitution
        publishLaunching()
        traceLaunch(
            "START bid=\(bundleID) token=\(token) t=\(Self.timeText(startedAt)) baseline=\(baseline.count) "
                + "target=\(Self.traceValue(targetPath)) "
                + "createsNewApplicationInstance=\(createsNewApplicationInstance ? 1 : 0) "
                + "allowsRunningApplicationSubstitution=\(allowsRunningApplicationSubstitution ? 1 : 0)"
        )

        // 실행 정책 안정화는 시작 후 1.5·3·5초에 확인하며 전체 세션은 20초로 제한.
        let recheckTask = Task { @MainActor [weak self] in
            for deadline in Self.launchPolicyRecheckDeadlines {
                let wait = max(
                    0,
                    startedAt + deadline - ProcessInfo.processInfo.systemUptime
                )
                if wait > 0 {
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                }
                guard !Task.isCancelled else { return }
                self?.evaluateLaunch(bundleID: bundleID, token: token)
            }
        }
        let timeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.evaluateLaunch(bundleID: bundleID, token: token)
        }
        let tasksAttached = launchSessions.update(bundleID: bundleID, token: token) { session in
            session.policyRecheckTask = recheckTask
            session.timeoutTask = timeoutTask
        }
        guard tasksAttached else {
            recheckTask.cancel()
            timeoutTask.cancel()
            return false
        }

        NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { [weak self] app, error in
            Task { @MainActor [weak self] in
                self?.handleLaunchCompletion(
                    bundleID: bundleID,
                    token: token,
                    targetPath: targetPath,
                    createsNewApplicationInstance: createsNewApplicationInstance,
                    allowsRunningApplicationSubstitution: allowsRunningApplicationSubstitution,
                    app: app,
                    error: error
                )
            }
        }
        return true
    }

    /// 현재 세션 토큰에 해당하는 실행 완료만 반영하여 늦은 콜백의 새 세션 덮어쓰기 방지.
    private func handleLaunchCompletion(
        bundleID: String,
        token: UInt64,
        targetPath: String,
        createsNewApplicationInstance: Bool,
        allowsRunningApplicationSubstitution: Bool,
        app: NSRunningApplication?,
        error: Error?
    ) {
        let identity = app.flatMap { Self.processIdentity(pid: $0.processIdentifier) }
        guard
            launchSessions.update(
                bundleID: bundleID,
                token: token,
                { session in
                    session.app = app
                    session.processIdentity = identity
                    session.openFailed = error != nil
                }
            )
        else {
            traceLaunch(
                Self.launchCompletionTrace(
                    prefix: "SUPERSEDED",
                    bundleID: bundleID,
                    token: token,
                    targetPath: targetPath,
                    createsNewApplicationInstance: createsNewApplicationInstance,
                    allowsRunningApplicationSubstitution: allowsRunningApplicationSubstitution,
                    app: app,
                    error: error
                )
            )
            return
        }

        let policy = app.map { Self.activationPolicyText($0.activationPolicy) } ?? "unknown"
        if let error {
            launchLogger.error(
                "openApplication failed bundleID=\(bundleID, privacy: .public) error=\(error.localizedDescription, privacy: .public)"
            )
        }
        traceLaunch(
            Self.launchCompletionTrace(
                prefix: "OPENED",
                bundleID: bundleID,
                token: token,
                targetPath: targetPath,
                createsNewApplicationInstance: createsNewApplicationInstance,
                allowsRunningApplicationSubstitution: allowsRunningApplicationSubstitution,
                app: app,
                error: error,
                policy: policy
            )
        )
        evaluateLaunch(bundleID: bundleID, token: token)
    }

    /// 새 창 스냅샷이 도착하면 모든 진행 중 실행 세션의 해제 조건 즉시 재평가.
    func reconcileLaunchingStates(with newSnapshot: DockSnapshot) {
        guard !launchSessions.bundleIDs.isEmpty else { return }
        for entry in launchSessions.currentEntries {
            evaluateLaunch(bundleID: entry.bundleID, token: entry.token, snapshot: newSnapshot)
        }
    }

    /// 새 창·프로세스 세대·실행 정책·경과 시간으로 실행 대기 유지 여부 판정.
    private func evaluateLaunch(
        bundleID: String,
        token: UInt64,
        snapshot suppliedSnapshot: DockSnapshot? = nil
    ) {
        guard let entry = launchSessions.entry(for: bundleID), entry.token == token else {
            traceLaunch("SUPERSEDED bid=\(bundleID) token=\(token)")
            return
        }
        let session = entry.value
        let elapsed = max(0, ProcessInfo.processInfo.systemUptime - session.startedAt)
        let currentWindows = realWindowIdentities(
            in: suppliedSnapshot ?? snapshot(),
            bundleID: bundleID
        )
        let hasNewRealWindow = LaunchWindowBaselineDecision.hasNewWindow(
            baseline: session.baselineRealWindows,
            current: currentWindows
        )

        let targetPID = session.app?.processIdentifier
        let processObservation: LaunchGateDecision.ProcessObservation? = session.app.map { app in
            let currentIdentity = Self.processIdentity(pid: app.processIdentifier)
            return LaunchGateDecision.ProcessObservation(
                isAlive: ProcessLiveness.isAlive(pid: app.processIdentifier),
                generationMatches: session.processIdentity != nil && currentIdentity == session.processIdentity,
                activationPolicy: Self.launchActivationPolicy(app.activationPolicy),
                isFinishedLaunching: app.isFinishedLaunching,
                bundleDeclaresNoWindow: session.bundleDeclaresNoWindow
            )
        }
        // 같은 번들의 다른 일반 앱이 살아 있으면 한 프로세스의 종료만으로 실행 완료를 확정하지 않음.
        let hasOtherRegularProcess =
            NSRunningApplication
            .runningApplications(withBundleIdentifier: bundleID)
            .contains { app in
                app.processIdentifier != targetPID
                    && app.activationPolicy == .regular
                    && ProcessLiveness.isAlive(pid: app.processIdentifier)
            }
        let observation = LaunchGateDecision.Observation(
            openFailed: session.openFailed,
            hasNewRealWindow: hasNewRealWindow,
            launchedProcess: processObservation,
            hasOtherRegularProcess: hasOtherRegularProcess,
            elapsed: elapsed
        )
        let verdict = LaunchGateDecision.evaluate(observation)
        traceLaunchEvaluation(
            bundleID: bundleID,
            token: token,
            observation: observation,
            verdict: verdict
        )

        if case .release(let reason) = verdict {
            releaseLaunch(bundleID: bundleID, token: token, reason: reason, elapsed: elapsed)
        }
    }

    /// 일치하는 실행 세션만 제거하고 해당 재확인·제한 시간 작업 취소.
    private func releaseLaunch(
        bundleID: String,
        token: UInt64,
        reason: LaunchGateDecision.ReleaseReason,
        elapsed: TimeInterval
    ) {
        guard let session = launchSessions.remove(bundleID: bundleID, token: token) else {
            traceLaunch("SUPERSEDED bid=\(bundleID) token=\(token)")
            return
        }
        session.policyRecheckTask?.cancel()
        session.timeoutTask?.cancel()
        publishLaunching()
        traceLaunch(
            "RELEASE bid=\(bundleID) token=\(token) el=\(Self.timeText(elapsed)) "
                + "reason=\(String(describing: reason))"
        )
    }

    /// 모든 토큰을 먼저 제거해 취소와 동시에 도착한 콜백도 이전 세션을 찾지 못하도록 처리.
    func stopLaunchSessions() {
        let sessions = launchSessions.removeAll()
        for session in sessions {
            session.policyRecheckTask?.cancel()
            session.timeoutTask?.cancel()
        }
        publishLaunching()
    }

    private func publishLaunching() {
        onLaunchingChanged(launchSessions.bundleIDs)
    }

    /// 앱 대체 슬롯을 제외하고 생존한 프로세스 세대별 실제 창 ID 수집.
    private func realWindowIdentities(
        in snapshot: DockSnapshot,
        bundleID: String
    ) -> Set<LaunchWindowIdentity> {
        Set(
            StripItem.items(from: snapshot).compactMap { item in
                guard item.bundleIdentifier == bundleID,
                    !item.isAppLevelFallback,
                    ProcessLiveness.isAlive(pid: item.pid),
                    let startTime = ProcessLiveness.startTime(pid: item.pid)
                else {
                    return nil
                }
                return LaunchWindowIdentity(
                    chipID: item.id,
                    pid: item.pid,
                    startTimeSec: Int64(startTime.tv_sec),
                    startTimeUsec: Int64(startTime.tv_usec)
                )
            }
        )
    }

    /// PID 재사용을 다른 실행으로 구분하도록 생존 여부와 시작 시각을 함께 조회.
    private static func processIdentity(pid: pid_t) -> LaunchProcessIdentity? {
        guard ProcessLiveness.isAlive(pid: pid),
            let startTime = ProcessLiveness.startTime(pid: pid)
        else {
            return nil
        }
        return LaunchProcessIdentity(
            pid: pid,
            startTimeSec: Int64(startTime.tv_sec),
            startTimeUsec: Int64(startTime.tv_usec)
        )
    }

    /// 실행이 완료된 동일 번들의 비일반 프로세스 중 창 대기가 필요 없는 앱 선택.
    private static func settledNonRegularProcess(
        bundleID: String,
        bundleDeclaresNoWindow: Bool
    ) -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first { app in
            ProcessLiveness.isAlive(pid: app.processIdentifier)
                && LaunchGateDecision.runningProcessNeedsNoSession(
                    activationPolicy: launchActivationPolicy(app.activationPolicy),
                    isFinishedLaunching: app.isFinishedLaunching,
                    bundleDeclaresNoWindow: bundleDeclaresNoWindow
                )
        }
    }

    /// 알려지지 않은 새 시스템 정책도 판정 가능한 미확정 상태로 변환.
    private static func launchActivationPolicy(
        _ policy: NSApplication.ActivationPolicy
    ) -> LaunchGateDecision.ActivationPolicy {
        switch policy {
        case .regular: return .regular
        case .accessory: return .accessory
        case .prohibited: return .prohibited
        @unknown default: return .unknown
        }
    }

    private static func activationPolicyText(_ policy: NSApplication.ActivationPolicy) -> String {
        switch policy {
        case .regular: return "regular"
        case .accessory: return "accessory"
        case .prohibited: return "prohibited"
        @unknown default: return "unknown"
        }
    }

    /// 조회한 번들 메타데이터의 불리언·숫자·문자열 값으로 창 없는 앱 선언 판정.
    private static func bundleDeclaresNoWindow(in info: [String: Any]?) -> Bool {
        guard let info else { return false }
        func boolValue(_ key: String) -> Bool {
            if let value = info[key] as? Bool { return value }
            if let value = info[key] as? NSNumber { return value.boolValue }
            if let value = info[key] as? String {
                return ["1", "true", "yes"].contains(value.lowercased())
            }
            return false
        }
        return boolValue("LSUIElement") || boolValue("LSBackgroundOnly")
    }

    /// 선택한 설치 경로를 우선 검증하고 미지정 시 LaunchServices 후보 중 실행 대상 선택.
    static func resolveLaunchTarget(bundleID: String, preferredURL: URL?) -> AppLaunchTargetDecision.Candidate? {
        // 시작 메뉴의 표시 이름과 아이콘은 선택한 설치 경로에 속함.
        if let preferredURL {
            let info = CFBundleCopyInfoDictionaryInDirectory(preferredURL as CFURL) as? [String: Any]
            guard info?["CFBundleIdentifier"] as? String == bundleID else { return nil }
            return .init(url: preferredURL, declaresNoWindow: bundleDeclaresNoWindow(in: info))
        }
        let workspace = NSWorkspace.shared
        let preferred = workspace.urlForApplication(withBundleIdentifier: bundleID).map {
            AppLaunchTargetDecision.Candidate(
                url: $0,
                declaresNoWindow: bundleDeclaresNoWindow(
                    in: CFBundleCopyInfoDictionaryInDirectory($0 as CFURL) as? [String: Any]
                )
            )
        }
        let candidates = workspace.urlsForApplications(withBundleIdentifier: bundleID).map {
            AppLaunchTargetDecision.Candidate(
                url: $0,
                declaresNoWindow: bundleDeclaresNoWindow(
                    in: CFBundleCopyInfoDictionaryInDirectory($0 as CFURL) as? [String: Any]
                )
            )
        }
        return AppLaunchTargetDecision.select(
            launchServicesCandidates: candidates,
            preferred: preferred
        )
    }

    /// 요청 경로와 시스템이 반환한 앱 경로를 함께 남겨 다른 설치본 실행 여부 진단.
    private static func launchCompletionTrace(
        prefix: String,
        bundleID: String,
        token: UInt64,
        targetPath: String,
        createsNewApplicationInstance: Bool,
        allowsRunningApplicationSubstitution: Bool,
        app: NSRunningApplication?,
        error: Error?,
        policy suppliedPolicy: String? = nil
    ) -> String {
        let policy = suppliedPolicy ?? app.map { activationPolicyText($0.activationPolicy) } ?? "unknown"
        let returnedPath = app?.bundleURL.map { canonicalPath in
            AppLaunchTargetDecision.canonicalPath(canonicalPath)
        }
        return "\(prefix) bid=\(bundleID) token=\(token) target=\(traceValue(targetPath)) "
            + "createsNewApplicationInstance=\(createsNewApplicationInstance ? 1 : 0) "
            + "allowsRunningApplicationSubstitution=\(allowsRunningApplicationSubstitution ? 1 : 0) "
            + "pid=\(app.map { String($0.processIdentifier) } ?? "nil") policy=\(policy) "
            + "returned=\(returnedPath.map(traceValue) ?? "nil") "
            + "error=\(error.map { traceValue($0.localizedDescription) } ?? "nil")"
    }

    private static func traceValue(_ value: String) -> String {
        String(reflecting: value)
    }

    /// 판정 근거가 달라질 때만 기록해 주기적인 동일 상태 로그 억제.
    private func traceLaunchEvaluation(
        bundleID: String,
        token: UInt64,
        observation: LaunchGateDecision.Observation,
        verdict: LaunchGateDecision.Verdict
    ) {
        guard Self.launchTraceEnabled else { return }
        let process = observation.launchedProcess
        let classification = [
            "fail=\(observation.openFailed ? 1 : 0)",
            "win=\(observation.hasNewRealWindow ? 1 : 0)",
            "alive=\(process.map { $0.isAlive ? 1 : 0 } ?? -1)",
            "gen=\(process.map { $0.generationMatches ? 1 : 0 } ?? -1)",
            "policy=\(process.map { String(describing: $0.activationPolicy) } ?? "unknown")",
            "fin=\(process.map { $0.isFinishedLaunching ? 1 : 0 } ?? -1)",
            "decl=\(process.map { $0.bundleDeclaresNoWindow ? 1 : 0 } ?? -1)",
            "other=\(observation.hasOtherRegularProcess ? 1 : 0)",
            "verdict=\(String(describing: verdict))",
        ].joined(separator: " ")
        guard launchSessions.entry(for: bundleID)?.value.lastTraceClassification != classification else {
            return
        }
        _ = launchSessions.update(bundleID: bundleID, token: token) { session in
            session.lastTraceClassification = classification
        }
        traceLaunch(
            "EVAL bid=\(bundleID) token=\(token) el=\(Self.timeText(observation.elapsed)) \(classification)"
        )
    }

    private func traceLaunch(_ message: String) {
        guard Self.launchTraceEnabled else { return }
        print("[launch] \(message)")
    }

    private static func timeText(_ value: TimeInterval) -> String {
        String(format: "%.3f", value)
    }

}
