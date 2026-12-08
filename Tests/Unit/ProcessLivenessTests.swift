import Darwin
import Foundation
import XCTest

final class ProcessLivenessTests: XCTestCase {

    func testInvalidPIDsAreNeverPassedThroughAsAlive() {
        XCTAssertFalse(ProcessLiveness.isAlive(pid: 0))
        XCTAssertFalse(ProcessLiveness.isAlive(pid: -1))
        XCTAssertFalse(ProcessLiveness.isAlive(pid: -42))
        XCTAssertNil(ProcessLiveness.startTime(pid: 0))
        XCTAssertNil(ProcessLiveness.startTime(pid: -1))
    }

    // MARK: - 시스템 호출 오류별 프로세스 생존 판정

    func testInterpretSyscallSuccessIsAlive() {
        XCTAssertTrue(ProcessLiveness.interpret(result: 0, errorCode: 0))
    }

    func testInterpretESRCHIsDead() {
        XCTAssertFalse(ProcessLiveness.interpret(result: -1, errorCode: ESRCH))
    }

    func testInterpretEPERMIsAlive() {
        XCTAssertTrue(ProcessLiveness.interpret(result: -1, errorCode: EPERM))
    }

    func testInterpretEINTRIsAlive() {
        XCTAssertTrue(ProcessLiveness.interpret(result: -1, errorCode: EINTR))
    }

    func testInterpretEINVALIsAlive() {
        XCTAssertTrue(ProcessLiveness.interpret(result: -1, errorCode: EINVAL))
    }

    func testInterpretEAGAINIsAlive() {
        XCTAssertTrue(ProcessLiveness.interpret(result: -1, errorCode: EAGAIN))
    }

    func testInterpretUnknownErrnoIsAlive() {
        XCTAssertTrue(ProcessLiveness.interpret(result: -1, errorCode: 9999))
    }

    // MARK: - ProcessGenerationCache

    func testGenerationCacheServesOnlyTheSameProcessGeneration() {
        var starts: [pid_t: timeval] = [42: timeval(tv_sec: 100, tv_usec: 5)]
        let cache = ProcessGenerationCache<String>(startTime: { starts[$0] })
        XCTAssertNil(cache.value(for: 42))
        cache.remember("psn", for: 42)
        XCTAssertEqual(cache.value(for: 42), "psn")
        // 같은 PID라도 시작 시각이 바뀌면 이전 프로세스의 캐시 폐기.
        starts[42] = timeval(tv_sec: 100, tv_usec: 6)
        XCTAssertNil(cache.value(for: 42))
        starts[42] = timeval(tv_sec: 100, tv_usec: 5)
        XCTAssertNil(cache.value(for: 42))
        // 존재하지 않는 프로세스는 캐시 등록 제외.
        cache.remember("dead", for: 7)
        starts[7] = timeval(tv_sec: 1, tv_usec: 0)
        XCTAssertNil(cache.value(for: 7))
    }

    // MARK: - 실제 시스템 호출로 생존 확인

    func testCurrentProcessIsAlive() {
        let pid = getpid()
        XCTAssertTrue(ProcessLiveness.isAlive(pid: pid))
    }

    /// posix_spawn으로 /usr/bin/true를 실행하고 waitpid로 회수한 뒤 종료 확인.
    /// 회수된 프로세스에는 kill(pid, 0)이 ESRCH를 반환.
    func testReapedChildProcessIsDead() {
        var pid: pid_t = 0
        let argv: [UnsafeMutablePointer<CChar>?] = [
            strdup("/usr/bin/true"),
            nil,
        ]
        let envp: [UnsafeMutablePointer<CChar>?] = [nil]
        defer {
            for pointer in argv.compactMap({ $0 }) { free(pointer) }
            for pointer in envp.compactMap({ $0 }) { free(pointer) }
        }
        let spawnResult = posix_spawn(&pid, "/usr/bin/true", nil, nil, argv, envp)
        XCTAssertEqual(spawnResult, 0, "posix_spawn of /usr/bin/true should succeed")

        var status: Int32 = 0
        let waitResult = waitpid(pid, &status, 0)
        XCTAssertEqual(waitResult, pid, "waitpid should reap the child")

        XCTAssertFalse(ProcessLiveness.isAlive(pid: pid))
    }
}
