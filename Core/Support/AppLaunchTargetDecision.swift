import AppKit
import Foundation

/// 찾은 앱 번들 중 실행할 대상을 선택. 파일 조회는 호출자가 수행.
enum AppLaunchTargetDecision {
    struct Candidate: Equatable {
        let url: URL
        let isNested: Bool
        let declaresNoWindow: Bool

        init(url: URL, declaresNoWindow: Bool) {
            self.url = url
            self.isNested = AppLaunchTargetDecision.hasApplicationAncestor(of: url)
            self.declaresNoWindow = declaresNoWindow
        }

        var isEligibleMainApplication: Bool {
            !isNested && !declaresNoWindow
        }
    }

    /// 창을 표시할 수 있는 선호 앱을 우선하고, 일반 앱이 없을 때만 원래 후보로 복귀.
    static func select(
        launchServicesCandidates: [Candidate],
        preferred: Candidate?
    ) -> Candidate? {
        let candidates = orderedUniqueCandidates(
            launchServicesCandidates: launchServicesCandidates,
            preferred: preferred
        )

        if let preferred, preferred.isEligibleMainApplication {
            return preferred
        }
        if let mainApplication = candidates.first(where: \.isEligibleMainApplication) {
            return mainApplication
        }
        return preferred ?? candidates.first
    }

    /// Launch Services 순서를 유지하며 심볼릭 링크가 가리키는 같은 앱은 한 번만 포함.
    static func orderedUniqueCandidates(
        launchServicesCandidates: [Candidate],
        preferred: Candidate?
    ) -> [Candidate] {
        var canonicalPaths = Set<String>()
        return (launchServicesCandidates + [preferred].compactMap { $0 }).filter { candidate in
            canonicalPaths.insert(canonicalPath(candidate.url)).inserted
        }
    }

    /// 경로 표기 차이와 심볼릭 링크를 정리한 실제 파일 URL.
    static func canonicalURL(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
    }

    static func canonicalPath(_ url: URL) -> String {
        canonicalURL(url).path
    }

    /// 상위 경로에 앱 번들이 있으면 내장된 보조 앱으로 분류.
    private static func hasApplicationAncestor(of url: URL) -> Bool {
        canonicalURL(url).deletingLastPathComponent().pathComponents.contains { component in
            (component as NSString).pathExtension.caseInsensitiveCompare("app") == .orderedSame
        }
    }
}

enum AppLaunchOpenConfiguration {
    /// 선택한 앱을 재사용하며 다른 경로에서 실행 중인 앱으로 대체하지 않음.
    static func make() -> NSWorkspace.OpenConfiguration {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = false
        configuration.allowsRunningApplicationSubstitution = false
        return configuration
    }
}
