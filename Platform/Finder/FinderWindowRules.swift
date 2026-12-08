import ApplicationServices
import CoreGraphics
import Foundation

enum FinderWindowRules {
    static let bundleIdentifier = "com.apple.finder"

    static func isFinder(bundleIdentifier: String?) -> Bool {
        bundleIdentifier == Self.bundleIdentifier
    }

    /// 주 창 또는 최소화된 Finder 대화상자에서 제목과 40포인트 이상 크기를 확인.
    static func isTrackable(
        title: String?,
        role: String?,
        subrole: String?,
        bounds: CGRect?,
        isMinimized: Bool
    ) -> Bool {
        guard
            AXTaskbarWindowRules.isMainWindow(
                role: role,
                subrole: subrole,
                bounds: bounds
            ) || isMinimizedMainWindow(role: role, subrole: subrole, isMinimized: isMinimized)
        else {
            return false
        }

        guard let bounds, bounds.width >= 40, bounds.height >= 40 else {
            return false
        }

        guard let normalized = normalizedTitle(title),
            genericTitles.contains(normalized) == false
        else {
            return false
        }

        return true
    }

    /// Finder는 최소화된 폴더 창·탭·정보·복사 진행 창을 AXDialog로 보고하고, 복원 후 AXStandardWindow로 변경.
    /// 시작 전 최소화된 창도 추적하도록 이 조합만 예외 허용. 제목·프레임 검사는 동일하게 적용.
    private static func isMinimizedMainWindow(role: String?, subrole: String?, isMinimized: Bool) -> Bool {
        isMinimized
            && role == (kAXWindowRole as String)
            && subrole == (kAXDialogSubrole as String)
    }

    static func normalizedTitle(_ title: String?) -> String? {
        let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let trimmed, trimmed.isEmpty == false else { return nil }
        return trimmed.lowercased()
    }

    static func matchesGenericTitle(_ title: String?) -> Bool {
        normalizedTitle(title).map(genericTitles.contains) ?? false
    }

    private static let genericTitles: Set<String> = [
        "finder",
        "访达",
    ]
}
