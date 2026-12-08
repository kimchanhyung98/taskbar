import Darwin
import Foundation

/// POSIX kill(pid, 0)만으로 판정하는 프로세스 생존 규칙.
/// LaunchServices의 일시적인 nil은 종료 근거로 사용하지 않음. 잘못 제거하면 재등록과 5초 순서 유예가 겹쳐 카드 중복 가능.
/// ESRCH만 종료로 확정하고 EPERM 등 나머지 오류는 보수적으로 생존 처리. AppKit·AX 의존 없이 오류별 검증 가능.
enum ProcessLiveness {
    /// 유효한 양수 PID만 신호 전송 없이 조회하여 그룹 프로세스 검사를 방지.
    static func isAlive(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        return interpret(result: kill(pid, 0), errorCode: errno)
    }

    /// 시스템 호출 없이 반환값·errno를 해석. 성공 또는 ESRCH 외 오류는 생존으로 판정.
    /// EPERM·EINTR·EINVAL·EAGAIN은 종료 근거가 아니므로 LaunchServices 재조회로 대체하지 않음.
    static func interpret(result: Int32, errorCode: Int32) -> Bool {
        if result == 0 { return true }
        return errorCode != ESRCH
    }

    /// KERN_PROC_PID의 시작 시각을 읽어 같은 PID가 재사용된 프로세스 세대 구분.
    /// nil일 수 있는 NSRunningApplication.launchDate 대신 POSIX 정보를 사용하며 실패·빈 조회는 nil 반환.
    /// 없는 PID도 sysctl이 성공하면서 size=0을 반환할 수 있으므로 두 값을 함께 확인.
    static func startTime(pid: pid_t) -> timeval? {
        guard pid > 0 else { return nil }
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        let result = sysctl(&mib, u_int(mib.count), &info, &size, nil, 0)
        guard result == 0, size > 0 else { return nil }
        return info.kp_proc.p_starttime
    }
}

/// PID와 시작 시각이 같은 프로세스 세대에 한해 이전 조회값을 재사용하는 잠금 기반 캐시.
/// GetProcessForPID 등 LaunchServices 조회가 잠시 실패해도 같은 세대의 값은 유지. 동시 실행 큐의 조회 허용.
final class ProcessGenerationCache<Value> {
    private struct Entry {
        let startTime: timeval
        let value: Value
    }

    private var entries: [pid_t: Entry] = [:]
    private let lock = NSLock()
    private let startTime: (pid_t) -> timeval?

    init(startTime: @escaping (pid_t) -> timeval? = ProcessLiveness.startTime(pid:)) {
        self.startTime = startTime
    }

    /// 현재 시작 시각을 확인한 값만 잠금 안에서 기록.
    func remember(_ value: Value, for pid: pid_t) {
        guard let start = startTime(pid) else { return }
        lock.lock()
        defer { lock.unlock() }
        entries[pid] = Entry(startTime: start, value: value)
    }

    /// 기록이 없거나 시작 시각을 읽지 못하면 nil 반환하고 PID 재사용이 확인되면 이전 값 제거.
    func value(for pid: pid_t) -> Value? {
        guard let start = startTime(pid) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        guard let entry = entries[pid],
            entry.startTime.tv_sec == start.tv_sec, entry.startTime.tv_usec == start.tv_usec
        else {
            entries[pid] = nil
            return nil
        }
        return entry.value
    }
}
