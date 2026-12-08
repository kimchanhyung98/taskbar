import Foundation

/// 개발 환경에서 실행한 Taskbar가 다른 앱에 터미널 언어·세션 설정을 전달하지 않도록 시작 시 제거.
enum ProcessEnvironmentScrub {
    static let exactKeys: Set<String> = [
        "LANG", "COLORTERM", "SHELL", "SHLVL",
        "TERM", "TERM_PROGRAM", "TERM_PROGRAM_VERSION", "TERM_SESSION_ID",
    ]
    static let prefixes: [String] = ["LC_", "CLAUDE_", "GHOSTTY_"]

    /// 정리 대상인 정확한 키와 접두사를 찾고 실행 순서를 일정하게 유지.
    static func keysToUnset(in environment: [String: String]) -> [String] {
        environment.keys
            .filter { key in exactKeys.contains(key) || prefixes.contains(where: { key.hasPrefix($0) }) }
            .sorted()
    }

    /// 다른 앱을 실행하기 전에 현재 프로세스의 개발 환경 변수를 제거.
    static func apply(environment: [String: String] = ProcessInfo.processInfo.environment) {
        for key in keysToUnset(in: environment) {
            unsetenv(key)
        }
    }
}
