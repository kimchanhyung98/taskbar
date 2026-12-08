import Foundation

/// 로그인 항목이 개발 빌드를 실행한 경우에도 메뉴에서 실제 실행 중인 번들의 출처 표시.
enum BuildProvenance {
    /// 이름이 비슷한 다른 디렉터리와 구분하도록 끝의 경로 구분자까지 포함.
    static let installedPrefix = "/Applications/"

    /// 디버그 빌드 표시를 설치 위치보다 우선하고 정식 설치된 릴리스는 접미사 생략.
    static func suffix(isDebugBuild: Bool, bundlePath: String) -> String? {
        if isDebugBuild { return String(localized: "Debug Build") }
        return bundlePath.hasPrefix(installedPrefix) ? nil : String(localized: "Not Installed")
    }

    /// 버전·빌드 중 있는 정보만 사용하고 둘 다 없으면 버전 행 생략.
    static func versionTitle(
        version: String?,
        build: String?,
        isDebugBuild: Bool,
        bundlePath: String
    ) -> String? {
        let base: String
        switch (version, build) {
        case let (version?, build?): base = String(format: String(localized: "Version %@ (%@)"), version, build)
        case let (version?, nil): base = String(format: String(localized: "Version %@"), version)
        case let (nil, build?): base = String(format: String(localized: "Version (%@)"), build)
        case (nil, nil): return nil
        }
        guard let suffix = suffix(isDebugBuild: isDebugBuild, bundlePath: bundlePath) else {
            return base
        }
        return "\(base) · \(suffix)"
    }
}
