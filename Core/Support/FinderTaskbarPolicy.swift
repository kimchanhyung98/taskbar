import Foundation

enum FinderTaskbarPolicy {
    static let bundleID = "com.apple.finder"

    /// 시스템 Finder는 표시 이름과 무관하게 번들 ID로 식별.
    static func isFinder(_ bundleID: String?) -> Bool {
        bundleID == Self.bundleID
    }

    /// Finder는 항상 실행 중이므로, 창을 모두 닫으면 사용자가 선택한 고정 설정을 따름.
    static func showsAppLevelEntry(isKept: Bool) -> Bool {
        isKept
    }

}
