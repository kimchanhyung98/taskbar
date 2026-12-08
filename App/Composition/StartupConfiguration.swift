import AppKit
import CryptoKit

/// 고정 경로의 JSON을 시작 시 한 번 확인. 적용 이력은 앱 도메인에만 저장하고 원본은 읽기 전용.
@MainActor
enum StartupConfiguration {
    enum Outcome: Equatable {
        case missing, unchanged, applied, deferred
    }

    static let defaultURL = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent(".config/taskbar/settings.json")
    static let fingerprintKey = TaskbarIdentity.releaseID + ".configurationFile.lastAppliedSHA256"
    private(set) static var preservesSettingsOnDebugReset = false
    static var launchError: Error?

    /// 언어·설정 저장소 생성 전에 호출. 잘못된 파일도 개발 초기화로 기존 값을 지우지 않도록 보호.
    static func prepareForLaunch(apply: (() throws -> Outcome)? = nil) {
        launchError = nil
        do {
            preservesSettingsOnDebugReset = try (apply?() ?? applyIfChanged()) != .missing
        } catch {
            preservesSettingsOnDebugReset = true
            launchError = error
        }
    }

    /// 읽기·검증이 끝난 뒤에만 설정을 쓰고, 정상 적용한 내용의 해시만 기록.
    @discardableResult
    static func applyIfChanged(
        url: URL? = nil,
        defaults: UserDefaults = .standard,
        persistentDomainName: String? = nil,
        canApply: (() -> Bool)? = nil
    ) throws -> Outcome {
        let data: Data
        do {
            data = try TaskbarConfiguration.readData(from: url ?? defaultURL)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        }
        let fingerprint = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard defaults.string(forKey: fingerprintKey) != fingerprint else { return .unchanged }
        // 기존 인스턴스나 임시 설치본이 사용 중인 설정을 덮어쓰지 않도록 정상 재시작까지 보류.
        guard canApply?() ?? canApplyAtLaunch() else { return .deferred }
        let value = try TaskbarConfiguration.decode(data)
        try value.applyWhileStopped(defaults: defaults, persistentDomainName: persistentDomainName)
        defaults.set(fingerprint, forKey: fingerprintKey)
        defaults.synchronize()
        return .applied
    }

    private static func canApplyAtLaunch() -> Bool {
        let location = AppInstallLocation(
            bundleURL: Bundle.main.bundleURL,
            isReadOnlyVolume: PermissionService.systemReadOnlyVolumeCheck
        )
        guard !location.isTransient, let bundleID = Bundle.main.bundleIdentifier else { return false }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        return !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).contains {
            $0.processIdentifier != ownPID && !$0.isTerminated
        }
    }
}
