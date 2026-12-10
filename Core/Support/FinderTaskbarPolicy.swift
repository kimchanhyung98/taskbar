import Foundation

enum FinderTaskbarPolicy {
    static let bundleID = "com.apple.finder"

    /// 시스템 Finder는 표시 이름과 무관하게 번들 ID로 식별.
    static func isFinder(_ bundleID: String?) -> Bool {
        bundleID == Self.bundleID
    }

}
