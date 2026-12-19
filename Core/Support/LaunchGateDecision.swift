import Foundation

/// 실행 실패, 실제 창 생성, 프로세스 상태를 바탕으로 앱 실행 대기 표시의 종료 시점 결정.
enum LaunchGateDecision {
    static let policySettleDelay: TimeInterval = 1.5
    static let timeout: TimeInterval = 20

    /// 창이 생기기 전의 앱 단위 요청만 차단하고 실제 창 ID는 그대로 통과시킨다.
    static func isPendingFallback(windowID: String, launchingBundleIDs: Set<String>) -> Bool {
        guard !launchingBundleIDs.isEmpty, windowID.hasPrefix("app-") else { return false }
        return launchingBundleIDs.contains(String(windowID.dropFirst("app-".count)))
    }

    enum ActivationPolicy: Equatable {
        case regular
        case accessory
        case prohibited
        case unknown
    }

    struct ProcessObservation: Equatable {
        let isAlive: Bool
        let generationMatches: Bool
        let activationPolicy: ActivationPolicy
        let isFinishedLaunching: Bool
        let bundleDeclaresNoWindow: Bool

        init(
            isAlive: Bool,
            generationMatches: Bool,
            activationPolicy: ActivationPolicy,
            isFinishedLaunching: Bool,
            bundleDeclaresNoWindow: Bool
        ) {
            self.isAlive = isAlive
            self.generationMatches = generationMatches
            self.activationPolicy = activationPolicy
            self.isFinishedLaunching = isFinishedLaunching
            self.bundleDeclaresNoWindow = bundleDeclaresNoWindow
        }
    }

    struct Observation: Equatable {
        let openFailed: Bool
        let hasNewRealWindow: Bool
        let launchedProcess: ProcessObservation?
        let hasOtherRegularProcess: Bool
        let elapsed: TimeInterval

        init(
            openFailed: Bool,
            hasNewRealWindow: Bool,
            launchedProcess: ProcessObservation?,
            hasOtherRegularProcess: Bool,
            elapsed: TimeInterval
        ) {
            self.openFailed = openFailed
            self.hasNewRealWindow = hasNewRealWindow
            self.launchedProcess = launchedProcess
            self.hasOtherRegularProcess = hasOtherRegularProcess
            self.elapsed = elapsed
        }
    }

    enum ReleaseReason: Equatable {
        case openFailed
        case realWindow
        case processGone
        case accessoryProcess
        case timeout
    }

    enum Verdict: Equatable {
        case hold
        case release(ReleaseReason)
    }

    /// 열기 실패, 새 창, 프로세스 종료·정책, 20초 시간 초과 순으로 대기 해제 사유 선택.
    static func evaluate(_ observation: Observation) -> Verdict {
        if observation.openFailed {
            return .release(.openFailed)
        }
        if observation.hasNewRealWindow {
            return .release(.realWindow)
        }

        if let process = observation.launchedProcess {
            let processIsCurrent = process.isAlive && process.generationMatches
            if !processIsCurrent && !observation.hasOtherRegularProcess {
                return .release(.processGone)
            }

            // 다른 일반 프로세스가 없고 앱 실행이 완료됐으며 요청 후 1.5초가 지났을 때만 창 없는 앱으로 판단.
            let policyHasSettled =
                observation.elapsed >= policySettleDelay
                && process.isFinishedLaunching
            if processIsCurrent && policyHasSettled && !observation.hasOtherRegularProcess {
                switch process.activationPolicy {
                case .accessory:
                    return .release(.accessoryProcess)
                case .prohibited where process.bundleDeclaresNoWindow:
                    return .release(.accessoryProcess)
                case .regular, .prohibited, .unknown:
                    break
                }
            }
        }

        if observation.elapsed >= timeout {
            return .release(.timeout)
        }
        return .hold
    }

    /// 이미 실행을 마친 보조 앱 또는 창이 없다고 선언한 실행 금지 정책 앱에는 대기 세션 생략.
    static func runningProcessNeedsNoSession(
        activationPolicy: ActivationPolicy,
        isFinishedLaunching: Bool,
        bundleDeclaresNoWindow: Bool
    ) -> Bool {
        guard isFinishedLaunching else { return false }
        switch activationPolicy {
        case .accessory:
            return true
        case .prohibited:
            return bundleDeclaresNoWindow
        case .regular, .unknown:
            return false
        }
    }
}

/// 실행한 번들의 창을 호스트 프로세스에 관계없이 비교해 새로 나타난 실제 창을 확인.
enum LaunchWindowBaselineDecision {
    static func hasNewWindow<Identity: Hashable>(
        baseline: Set<Identity>,
        current: Set<Identity>
    ) -> Bool {
        !current.subtracting(baseline).isEmpty
    }
}

/// 번들마다 유효한 세션 토큰을 하나만 유지해 이전 완료·시간 초과 콜백이 새 실행에 영향을 주지 않도록 관리.
struct LaunchSessionTokenRegistry<Value> {
    private struct StoredEntry {
        let token: UInt64
        var value: Value
    }

    private var entries: [String: StoredEntry] = [:]
    private var nextToken: UInt64 = 1

    var bundleIDs: Set<String> {
        Set(entries.keys)
    }

    var currentEntries: [(bundleID: String, token: UInt64, value: Value)] {
        entries.keys.sorted().compactMap { bundleID in
            guard let entry = entries[bundleID] else { return nil }
            return (bundleID: bundleID, token: entry.token, value: entry.value)
        }
    }

    /// 같은 번들의 세션이 열려 있으면 팩토리를 호출하지 않아 앱 중복 실행 방지.
    mutating func begin(
        bundleID: String,
        makeValue: (UInt64) -> Value
    ) -> UInt64? {
        guard entries[bundleID] == nil else { return nil }

        let token = nextToken
        nextToken = token == UInt64.max ? 1 : token + 1
        entries[bundleID] = StoredEntry(token: token, value: makeValue(token))
        return token
    }

    func entry(for bundleID: String) -> (token: UInt64, value: Value)? {
        guard let entry = entries[bundleID] else { return nil }
        return (token: entry.token, value: entry.value)
    }

    /// 현재 토큰과 일치하는 세션에만 변경 적용.
    @discardableResult
    mutating func update(
        bundleID: String,
        token: UInt64,
        _ updateValue: (inout Value) -> Void
    ) -> Bool {
        guard var entry = entries[bundleID], entry.token == token else { return false }
        updateValue(&entry.value)
        entries[bundleID] = entry
        return true
    }

    /// 현재 토큰과 일치할 때만 세션을 제거하고 저장값 반환.
    mutating func remove(bundleID: String, token: UInt64) -> Value? {
        guard let entry = entries[bundleID], entry.token == token else { return nil }
        entries.removeValue(forKey: bundleID)
        return entry.value
    }

    /// 전체 세션을 닫고 후속 정리 대상은 번들 ID 순서로 반환.
    mutating func removeAll() -> [Value] {
        let values = currentEntries.map { $0.value }
        entries.removeAll()
        return values
    }
}
