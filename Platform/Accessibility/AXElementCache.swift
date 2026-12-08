import ApplicationServices
import CoreGraphics
import Foundation

/// 창 조사에서 얻은 AX 요소를 PID와 CG 창 ID로 캐시해 클릭 시 재탐색을 줄임.
/// 새 AX 참조는 스냅샷 동등성에서 제외해 0.5초 주기의 불필요한 화면 갱신 방지.
/// 창 소멸·프로세스 종료·CG 전체 목록에서 누락 시 제거. 최소화로 AX 목록에서 빠진 창은 유지.
final class AXElementCache: @unchecked Sendable {
    static let shared = AXElementCache()

    /// 캐시 비활성화 시 CG 창 ID 탐색과 제목·프레임 탐색을 사용.
    static let isEnabled = DebugSwitch.axElementCache.isEnabled(in: ProcessInfo.processInfo.environment)

    struct Key: Hashable {
        let pid: pid_t
        let cgWindowID: CGWindowID
    }

    private let lock = NSLock()
    private var elements: [Key: AXUIElement] = [:]

    init() {}

    /// 유효한 PID와 창 ID 조합에 최신 조사 결과를 저장.
    func store(pid: pid_t, cgWindowID: CGWindowID, element: AXUIElement) {
        guard pid > 0, cgWindowID != 0 else { return }
        lock.lock()
        elements[Key(pid: pid, cgWindowID: cgWindowID)] = element
        lock.unlock()
    }

    func element(pid: pid_t, cgWindowID: CGWindowID) -> AXUIElement? {
        guard pid > 0, cgWindowID != 0 else { return nil }
        lock.lock()
        defer { lock.unlock() }
        return elements[Key(pid: pid, cgWindowID: cgWindowID)]
    }

    func remove(pid: pid_t, cgWindowID: CGWindowID) {
        lock.lock()
        elements.removeValue(forKey: Key(pid: pid, cgWindowID: cgWindowID))
        lock.unlock()
    }

    /// 프로세스 종료 시 해당 PID의 요소를 모두 제거해 다음 프로세스에 재사용되지 않도록 처리.
    func removeAll(pid: pid_t) {
        lock.lock()
        elements = elements.filter { $0.key.pid != pid }
        lock.unlock()
    }

    /// 화면 밖 창을 포함한 CG 전체 목록에 남은 요소만 보존해 창 ID 재사용에 대비.
    func retain(pid: pid_t, liveCGWindowIDs: Set<CGWindowID>) {
        lock.lock()
        elements = elements.filter { $0.key.pid != pid || liveCGWindowIDs.contains($0.key.cgWindowID) }
        lock.unlock()
    }

    #if DEBUG
    /// 잠금을 잡은 상태에서 전체 항목 수 확인.
    var countForTesting: Int {
        lock.lock()
        defer { lock.unlock() }
        return elements.count
    }

    func containsForTesting(pid: pid_t, cgWindowID: CGWindowID) -> Bool {
        element(pid: pid, cgWindowID: cgWindowID) != nil
    }
    #endif
}

/// 현재 PID의 캐시에서 CG 전체 목록에 없는 ID만 제거 대상으로 선택.
enum AXElementCacheRetention {
    /// CG 목록에 남은 최소화 창은 AX에서 일시적으로 보이지 않아도 유지.
    static func expired(
        cachedCGWindowIDs: Set<CGWindowID>,
        liveCGWindowIDs: Set<CGWindowID>
    ) -> Set<CGWindowID> {
        cachedCGWindowIDs.subtracting(liveCGWindowIDs)
    }
}
