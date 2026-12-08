import XCTest

@testable import Taskbar

final class ProcessEnvironmentScrubTests: XCTestCase {
    /// 터미널과 에이전트에서 상속된 환경 변수 제거 검증.
    func testTerminalAndAgentVariablesAreUnset() {
        let env = [
            "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8", "SHELL": "/bin/zsh",
            "TERM_PROGRAM": "ghostty", "TERM": "xterm-ghostty",
            "CLAUDE_CODE_SESSION_ID": "x", "CLAUDE_PID": "1",
        ]
        XCTAssertEqual(
            ProcessEnvironmentScrub.keysToUnset(in: env),
            ["CLAUDE_CODE_SESSION_ID", "CLAUDE_PID", "LANG", "LC_ALL", "SHELL", "TERM", "TERM_PROGRAM"]
        )
    }

    /// 앱 자체 스위치와 시스템·경로 변수 보존 검증.
    func testOwnSwitchesAndSystemVariablesSurvive() {
        let env = [
            "DOCK_LAUNCH_TRACE": "1", "DOCK_INVENTORY_LOG": "1",
            "PATH": "/usr/bin", "HOME": "/Users/x", "TMPDIR": "/tmp",
            "__CF_USER_TEXT_ENCODING": "0x1F5:0x19:0x34", "__CFBundleIdentifier": "io.github.kimchanhyung98.taskbar",
        ]
        XCTAssertTrue(ProcessEnvironmentScrub.keysToUnset(in: env).isEmpty)
    }

    /// Launchpad·로그인 항목의 정상 환경은 변경하지 않음.
    func testCleanEnvironmentIsNoOp() {
        XCTAssertTrue(ProcessEnvironmentScrub.keysToUnset(in: [:]).isEmpty)
    }

    /// 시험용 CLAUDE_ 키에 실제 unsetenv가 적용되는지 검증.
    func testApplyUnsetsFromProcessEnvironment() {
        let previous = ProcessInfo.processInfo.environment["CLAUDE_SCRUB_PROBE"]
        defer {
            if let previous {
                setenv("CLAUDE_SCRUB_PROBE", previous, 1)
            } else {
                unsetenv("CLAUDE_SCRUB_PROBE")
            }
        }
        setenv("CLAUDE_SCRUB_PROBE", "1", 1)
        XCTAssertEqual(ProcessInfo.processInfo.environment["CLAUDE_SCRUB_PROBE"], "1")
        // 시험용 키만 제거해 테스트 실행기의 언어·터미널 환경 보존.
        ProcessEnvironmentScrub.apply(environment: ["CLAUDE_SCRUB_PROBE": "1"])
        XCTAssertNil(ProcessInfo.processInfo.environment["CLAUDE_SCRUB_PROBE"])
    }
}
