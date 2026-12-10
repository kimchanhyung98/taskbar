import Foundation

/// 로그인 항목이 개발 빌드를 실행한 경우에도 메뉴에서 실제 실행 중인 번들의 출처 표시.
enum BuildProvenance {
    static func isUnderApplications(_ path: String) -> Bool {
        ["/Applications", NSHomeDirectory() + "/Applications"].contains { root in
            path == root || path.hasPrefix(root + "/")
        }
    }

    /// 디버그 빌드 표시를 설치 위치보다 우선하고 정식 설치된 릴리스는 접미사 생략.
    static func suffix(isDebugBuild: Bool, bundlePath: String) -> String? {
        if isDebugBuild { return String(localized: "Debug Build") }
        return isUnderApplications(URL(fileURLWithPath: bundlePath).standardizedFileURL.path)
            ? nil : String(localized: "Not Installed")
    }

    /// 버전·빌드 중 있는 정보만 사용하고 둘 다 없으면 버전 행 생략.
    static func versionTitle(
        version: String?,
        build: String?,
        isDebugBuild: Bool,
        bundlePath: String,
        releaseChannel: String? = nil
    ) -> String? {
        let displayVersion = version.map {
            releaseChannel == "beta" && !$0.contains("-") ? "\($0)-beta" : $0
        }
        let base: String
        switch (displayVersion, build) {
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
