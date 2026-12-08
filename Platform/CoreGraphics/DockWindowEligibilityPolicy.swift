import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

/// 앱 정책·제목·창 크기로 작업표시줄의 시스템 표면과 사용자 창 구분.
struct DockWindowEligibilityPolicy {
    static let selfBundleIdentifier = TaskbarIdentity.bundleID

    enum Decision: Equatable {
        case keep
        case filter
    }

    enum Verdict: String, Equatable, CaseIterable {
        case eligible, selfApp, transparent
        case systemSurfaceBundle, systemSurfaceAppName, systemSurfaceExtension
        case systemSurfaceExecutable, systemSurfaceTitle
        case prohibitedPolicy, accessoryWithoutTitleOrTooSmall, emptyTitleNotStandardOrTooSmall
        case belowNormalLayer, feishuNotMainWindow, finderNotTrackable, notMainWindow
    }

    struct Candidate {
        let bundleIdentifier: String?
        let appName: String
        let title: String?
        let subrole: String?
        let bounds: CGRect?
        let alpha: Double?
        let activationPolicy: NSApplication.ActivationPolicy
        let executablePath: String?
    }

    func evaluate(_ candidate: Candidate) -> Decision {
        verdict(candidate) == .eligible ? .keep : .filter
    }

    /// 자체 앱·투명 창·시스템 표면을 먼저 제외한 뒤 앱 활성화 정책별 조건 적용.
    func verdict(_ candidate: Candidate) -> Verdict {
        if candidate.bundleIdentifier == Self.selfBundleIdentifier {
            return .selfApp
        }

        if candidate.alpha == 0 {
            return .transparent
        }

        if FeishuBundleRules.isFeishu(bundleIdentifier: candidate.bundleIdentifier) {
            return .eligible
        }

        if let rejection = systemSurfaceVerdict(candidate) { return rejection }

        switch candidate.activationPolicy {
        case .prohibited:
            return .prohibitedPolicy
        case .accessory:
            guard hasTitle(candidate.title),
                hasMinimumFrame(candidate.bounds)
            else {
                return .accessoryWithoutTitleOrTooSmall
            }
            return .eligible
        case .regular:
            if hasTitle(candidate.title) {
                return .eligible
            }
            guard candidate.subrole == (kAXStandardWindowSubrole as String),
                hasMinimumFrame(candidate.bounds)
            else {
                return .emptyTitleNotStandardOrTooSmall
            }
            return .eligible
        @unknown default:
            return hasTitle(candidate.title) ? .eligible : .emptyTitleNotStandardOrTooSmall
        }
    }

    /// 번들 ID, 프로세스 이름, 실행 경로와 제목으로 시스템 보조 표면 제외.
    private func systemSurfaceVerdict(_ candidate: Candidate) -> Verdict? {
        if let bundleIdentifier = candidate.bundleIdentifier,
            filteredBundleIdentifiers.contains(bundleIdentifier)
        {
            return .systemSurfaceBundle
        }

        if filteredAppNames.contains(candidate.appName) {
            return .systemSurfaceAppName
        }

        if let executablePath = candidate.executablePath {
            if executablePath.contains(".appex/") {
                return .systemSurfaceExtension
            }

            if filteredExecutablePathFragments.contains(where: { executablePath.contains($0) }) {
                return .systemSurfaceExecutable
            }
        }

        if let title = candidate.title?.trimmingCharacters(in: .whitespacesAndNewlines),
            filteredTitles.contains(title)
        {
            return .systemSurfaceTitle
        }

        return nil
    }

    /// 제목 주변 공백을 제거한 뒤 시스템 알림 표면 이름과 비교.
    static func matchesFilteredTitle(_ title: String?) -> Bool {
        guard let title else { return false }
        return DockWindowEligibilityPolicy().filteredTitles.contains(
            title.trimmingCharacters(in: .whitespacesAndNewlines)
        )
    }

    private func hasTitle(_ title: String?) -> Bool {
        guard let title else { return false }
        return title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
    }

    private func hasMinimumFrame(_ bounds: CGRect?) -> Bool {
        guard let bounds else { return false }
        return bounds.width >= 80 && bounds.height >= 40
    }

    private let filteredBundleIdentifiers: Set<String> = [
        "com.apple.notificationcenterui",
        "com.apple.controlcenter",
    ]

    private let filteredAppNames: Set<String> = [
        "Notification Center",
        "Control Center",
    ]

    private let filteredTitles: Set<String> = [
        "Notification Center",
        "通知中心",
    ]

    private let filteredExecutablePathFragments: [String] = [
        "ThemeWidgetControlViewService.xpc",
        "ChronoCore.framework/Support/chronod",
        "DockHelper.xpc",
        "com.apple.dock.extra.xpc",
        "ControlCenterHelper.xpc",
    ]
}

/// 앱 창 목록의 AX 형태 검사와 공통 제외 정책을 함께 적용. 불완전한 메타데이터로 작업 항목 생성 방지.
struct AppTrackerWindowEligibility {
    struct Application {
        let bundleIdentifier: String?
        let appName: String
        let activationPolicy: NSApplication.ActivationPolicy
        let executablePath: String?
    }

    private let policy = DockWindowEligibilityPolicy()

    func isEligible(
        title: String?,
        role: String?,
        subrole: String?,
        bounds: CGRect?,
        alpha: Double?,
        isMinimized: Bool,
        isBelowNormalLayer: Bool,
        application: Application
    ) -> Bool {
        verdict(
            title: title,
            role: role,
            subrole: subrole,
            bounds: bounds,
            alpha: alpha,
            isMinimized: isMinimized,
            isBelowNormalLayer: isBelowNormalLayer,
            application: application
        ) == .eligible
    }

    /// 공통 제외 정책을 통과한 창에 앱별 AX 역할·하위 역할 조건 추가 적용.
    func verdict(
        title: String?,
        role: String?,
        subrole: String?,
        bounds: CGRect?,
        alpha: Double?,
        isMinimized: Bool,
        isBelowNormalLayer: Bool,
        application: Application
    ) -> DockWindowEligibilityPolicy.Verdict {
        // 일반 창보다 아래 계층의 배경화면·위젯 제외. 계층 검사를 생략할 수 없도록 기본값 미제공.
        guard !isBelowNormalLayer else { return .belowNormalLayer }
        let candidate = DockWindowEligibilityPolicy.Candidate(
            bundleIdentifier: application.bundleIdentifier,
            appName: application.appName,
            title: title,
            subrole: subrole,
            bounds: bounds,
            alpha: alpha,
            activationPolicy: application.activationPolicy,
            executablePath: application.executablePath
        )
        let verdict = policy.verdict(candidate)
        guard verdict == .eligible else { return verdict }

        if FeishuBundleRules.isFeishu(bundleIdentifier: application.bundleIdentifier) {
            return AXTaskbarWindowRules.isMainWindow(role: role, subrole: subrole, bounds: bounds)
                ? .eligible : .feishuNotMainWindow
        }

        if FinderWindowRules.isFinder(bundleIdentifier: application.bundleIdentifier) {
            return FinderWindowRules.isTrackable(
                title: title,
                role: role,
                subrole: subrole,
                bounds: bounds,
                isMinimized: isMinimized
            ) ? .eligible : .finderNotTrackable
        }

        return AXTaskbarWindowRules.isMainWindow(role: role, subrole: subrole, bounds: bounds)
            ? .eligible : .notMainWindow
    }
}

enum FeishuBundleRules {
    private static let bundleIdentifiers: Set<String> = [
        "com.electron.lark",
        "com.feishu.app",
        "com.bytedance.lark",
    ]

    static func isFeishu(bundleIdentifier: String?) -> Bool {
        guard let bundleIdentifier else { return false }
        return bundleIdentifiers.contains(bundleIdentifier)
    }
}

/// 표준 창을 허용하고 하위 역할 미조회 시에만 최소 크기로 보조 판정.
enum AXTaskbarWindowRules {
    enum Decision: Equatable {
        case mainWindow
        case unconfirmedMainWindow
        case rejected

        var isAccepted: Bool {
            self != .rejected
        }
    }

    /// AXWindow 이외의 요소는 제외. 하위 역할이 있으면 크기만으로 표준 창을 추정하지 않음.
    static func decision(role: String?, subrole: String?, bounds: CGRect?) -> Decision {
        guard role == (kAXWindowRole as String) else { return .rejected }

        if subrole == (kAXStandardWindowSubrole as String) {
            return .mainWindow
        }

        guard subrole == nil, hasReasonableFrame(bounds) else {
            return .rejected
        }

        return .unconfirmedMainWindow
    }

    static func isMainWindow(role: String?, subrole: String?, bounds: CGRect?) -> Bool {
        decision(role: role, subrole: subrole, bounds: bounds).isAccepted
    }

    private static func hasReasonableFrame(_ bounds: CGRect?) -> Bool {
        guard let bounds else { return false }
        return bounds.width >= 80 && bounds.height >= 40
    }
}
