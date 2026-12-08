import ApplicationServices
import CoreGraphics
import XCTest

/// AX 캐시의 저장·만료 규칙 검증.
/// 종료된 창의 CG ID 재사용 차단, AX 목록에서 빠진 최소화 창은 CG 생존 여부로 보존.
final class AXElementCacheTests: XCTestCase {

    // MARK: - 창 목록에 남은 캐시 항목 유지

    /// CG 전체 목록에서 사라진 창만 캐시에서 제거.
    func testExpiredIsExactlyWhatLeftTheCGList() {
        let expired = AXElementCacheRetention.expired(
            cachedCGWindowIDs: [1, 2, 3],
            liveCGWindowIDs: [2, 3, 4]
        )
        XCTAssertEqual(expired, [1])
    }

    /// 최소화 후 AXWindows에서 빠진 창도 CG 목록에 남아 있으면 보존.
    /// 최소화 창을 다시 활성화할 때 필요한 AX 요소 유지.
    func testWindowStillInCGListSurvivesEvenWhenAXNoLongerReportsIt() {
        let expired = AXElementCacheRetention.expired(
            cachedCGWindowIDs: [7],
            liveCGWindowIDs: [7]
        )
        XCTAssertTrue(expired.isEmpty)
    }

    func testEmptyCacheExpiresNothing() {
        XCTAssertTrue(
            AXElementCacheRetention.expired(cachedCGWindowIDs: [], liveCGWindowIDs: [1, 2]).isEmpty
        )
    }

    /// CG 전체 목록이 비면 생존 근거가 없는 캐시 항목 모두 제거.
    func testEmptyLiveListExpiresEverything() {
        XCTAssertEqual(
            AXElementCacheRetention.expired(cachedCGWindowIDs: [1, 2], liveCGWindowIDs: []),
            [1, 2]
        )
    }

    // MARK: - 프로세스와 창 ID별 캐시 저장·조회

    func testStoreAndLookupIsKeyedByPidAndWindow() {
        let cache = AXElementCache()
        let element = AXUIElementCreateApplication(getpid())

        cache.store(pid: 42, cgWindowID: 7, element: element)

        XCTAssertNotNil(cache.element(pid: 42, cgWindowID: 7))
        XCTAssertNil(cache.element(pid: 42, cgWindowID: 8), "同 pid 不同窗口不能串")
        XCTAssertNil(cache.element(pid: 43, cgWindowID: 7), "同窗口号不同 pid 不能串")
    }

    /// pid가 0 이하이거나 cgWindowID가 0인 식별자는 저장·조회 거부.
    func testInvalidIdentitiesAreRejectedOnStoreAndLookup() {
        let cache = AXElementCache()
        let element = AXUIElementCreateApplication(getpid())

        cache.store(pid: 0, cgWindowID: 7, element: element)
        cache.store(pid: -1, cgWindowID: 7, element: element)
        cache.store(pid: 42, cgWindowID: 0, element: element)

        XCTAssertEqual(cache.countForTesting, 0)
        XCTAssertNil(cache.element(pid: 0, cgWindowID: 7))
        XCTAssertNil(cache.element(pid: 42, cgWindowID: 0))
    }

    func testRemoveAllDropsOnlyThatProcess() {
        let cache = AXElementCache()
        let element = AXUIElementCreateApplication(getpid())
        cache.store(pid: 42, cgWindowID: 1, element: element)
        cache.store(pid: 42, cgWindowID: 2, element: element)
        cache.store(pid: 99, cgWindowID: 3, element: element)

        cache.removeAll(pid: 42)

        XCTAssertFalse(cache.containsForTesting(pid: 42, cgWindowID: 1))
        XCTAssertFalse(cache.containsForTesting(pid: 42, cgWindowID: 2))
        XCTAssertTrue(cache.containsForTesting(pid: 99, cgWindowID: 3))
    }

    /// 조회한 PID의 캐시만 정리하고 다른 프로세스의 항목은 보존.
    func testRetainOnlyPrunesTheGivenProcess() {
        let cache = AXElementCache()
        let element = AXUIElementCreateApplication(getpid())
        cache.store(pid: 42, cgWindowID: 1, element: element)
        cache.store(pid: 42, cgWindowID: 2, element: element)
        cache.store(pid: 99, cgWindowID: 1, element: element)

        cache.retain(pid: 42, liveCGWindowIDs: [2])

        XCTAssertFalse(cache.containsForTesting(pid: 42, cgWindowID: 1), "CG 里没有了，出列")
        XCTAssertTrue(cache.containsForTesting(pid: 42, cgWindowID: 2), "CG 里还在，留着")
        XCTAssertTrue(cache.containsForTesting(pid: 99, cgWindowID: 1), "别的进程不受影响")
    }

    func testRemoveDropsExactlyOneEntry() {
        let cache = AXElementCache()
        let element = AXUIElementCreateApplication(getpid())
        cache.store(pid: 42, cgWindowID: 1, element: element)
        cache.store(pid: 42, cgWindowID: 2, element: element)

        cache.remove(pid: 42, cgWindowID: 1)

        XCTAssertFalse(cache.containsForTesting(pid: 42, cgWindowID: 1))
        XCTAssertTrue(cache.containsForTesting(pid: 42, cgWindowID: 2))
    }
}
