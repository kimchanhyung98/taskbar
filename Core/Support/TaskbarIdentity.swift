import Foundation

enum TaskbarIdentity {
    static let releaseID = "io.github.kimchanhyung98.taskbar"
    static let debugID = releaseID + ".debug"
    /// 릴리스·디버그 번들 ID를 모두 Taskbar로 식별.
    static func isAppBundleID(_ id: String) -> Bool { id == releaseID || id == debugID }

    static let bundleID: String = {
        if let id = Bundle.main.bundleIdentifier, isAppBundleID(id) { return id }
        // WindowLab과 호스트 없는 테스트는 해당 빌드의 앱과 같은 로그 식별자를 사용.
        #if DEBUG
        return debugID
        #else
        return releaseID
        #endif
    }()
}
