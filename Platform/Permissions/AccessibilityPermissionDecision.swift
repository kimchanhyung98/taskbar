import Foundation

// MARK: - 앱 실행 위치 판정

/// 실행 중인 앱 사본의 위치 분류. 읽기 전용 볼륨과 App Translocation은 사본이 사라질 수 있어 권한 등록 차단.
enum AppInstallLocation: String, Equatable {
    case applications
    case readOnlyVolume
    case appTranslocation
    case other

    /// 볼륨 정보를 조회할 수 없으면 이동을 강제하지 않도록 쓰기 가능 위치로 취급.
    init(bundleURL: URL, isReadOnlyVolume: (URL) -> Bool?) {
        let url = bundleURL.standardizedFileURL
        let path = url.path

        if path.split(separator: "/").contains("AppTranslocation") {
            self = .appTranslocation
        } else if Self.isUnderApplications(path) {
            self = .applications
        } else if isReadOnlyVolume(url) == true {
            self = .readOnlyVolume
        } else {
            self = .other
        }
    }

    private static func isUnderApplications(_ path: String) -> Bool {
        for root in ["/Applications", NSHomeDirectory() + "/Applications"] {
            if path == root || path.hasPrefix(root + "/") { return true }
        }
        return false
    }

    /// 임시 사본은 TCC에 등록하지 않음.
    var allowsAccessibilityPrompt: Bool { !isTransient }

    /// 임시 사본은 이동 안내만 표시. 기존 인스턴스 인계·전역 단축키·권한 요청 생략.
    var isTransient: Bool {
        switch self {
        case .readOnlyVolume, .appTranslocation:
            return true
        case .applications, .other:
            return false
        }
    }
}

// MARK: - 권한 안내 상태

/// 설치 위치와 대기 시간으로 권한 안내 단계 선택. stalled는 일정 시간 미승인 상태이며 기존 TCC 기록의 유효성을 단정할 근거가 아님.
enum PermissionOnboardingState: Equatable {
    case moveToApplications(AppInstallLocation)
    case waiting
    case stalled
    case granted

    static func initial(installLocation: AppInstallLocation, isTrusted: Bool) -> Self {
        // 임시 사본은 이미 신뢰된 상태여도 설치 위치 안내를 먼저 표시.
        guard installLocation.allowsAccessibilityPrompt else {
            return .moveToApplications(installLocation)
        }
        return isTrusted ? .granted : .waiting
    }

    /// 이동 안내는 현재 사본에서 유지. 안정된 위치에서만 신뢰 상태와 대기 시간에 따라 갱신.
    func updated(isTrusted: Bool, elapsed: TimeInterval, stallAfter: TimeInterval) -> Self {
        if case .moveToApplications = self { return self }
        if isTrusted { return .granted }
        return elapsed >= stallAfter ? .stalled : .waiting
    }
}

// MARK: - 실행 중 권한 상실 감지

/// 실행 중 권한 상실을 확인해 사용자에게 복구 안내를 표시할 시점 판단.
/// 창 조정 세션의 스냅샷은 별도 0.2초 검사로 보호하고 권한 감시는 5초 주기로 판정.
struct PermissionLossDetector: Equatable {
    enum Verdict: Equatable {
        /// 권한이 확인되어 정상 상태 유지.
        case stable
        /// 첫 미승인 표본에서는 화면을 유지하고 창 스냅샷만 동결.
        case uncertain
        /// 미승인이 연속으로 관찰되고 최소 지속 시간을 충족한 상태.
        case lost
    }

    /// 타이머와 앱 활성화 이벤트가 연달아 들어와도 권한 상실을 확정하지 않도록 최소 5초 간격 적용.
    static let minimumSustained: TimeInterval = 5

    private var firstFalseAt: TimeInterval?
    private var consecutiveFalse = 0

    init() {}

    /// 시스템 가동 시간으로 미승인 지속 시간을 측정. 정상 표본이 들어오면 누적 상태 초기화.
    mutating func record(trusted: Bool, at: TimeInterval) -> Verdict {
        guard !trusted else {
            firstFalseAt = nil
            consecutiveFalse = 0
            return .stable
        }

        // 지연·역순 표본이 최초 미승인 기준점을 이동시키지 않도록 한 번만 기록.
        if firstFalseAt == nil { firstFalseAt = at }
        consecutiveFalse += 1

        let elapsed = max(0, at - (firstFalseAt ?? at))
        if consecutiveFalse >= 2, elapsed >= Self.minimumSustained { return .lost }
        return .uncertain
    }
}

// MARK: - 손쉬운 사용 설정 링크

enum AccessibilitySettingsLink {
    /// 앱 시작 경로와 상태 메뉴에서 공유하는 개인정보 보호 및 보안의 손쉬운 사용 설정 링크.
    static let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
}
