import XCTest

/// 배지 조회의 일시 정지 우선순위, 전체·대상 조회 분기, 10초 캐시 갱신 경계 검증.
final class BadgeReadPlanTests: XCTestCase {
    private func input(
        bundleIDs: [String] = ["com.tencent.xinWeChat"],
        taskbarVisible: Bool = true,
        hasCache: Bool = true,
        cacheAgeSeconds: TimeInterval = 3,
        rewalkRequested: Bool = false
    ) -> BadgeReadPlan.Input {
        BadgeReadPlan.Input(
            bundleIDs: bundleIDs,
            taskbarVisible: taskbarVisible,
            hasCache: hasCache,
            cacheAgeSeconds: cacheAgeSeconds,
            rewalkRequested: rewalkRequested
        )
    }

    func testBatchWrapsAndContinuesWhenTheLastSampledAppQuits() {
        let ids = ["a", "b", "c", "d", "e", "f", "g"]
        XCTAssertEqual(BadgeReadPlan.nextBatch(in: ids, after: nil), ["a", "b", "c", "d"])
        XCTAssertEqual(BadgeReadPlan.nextBatch(in: ids, after: "d"), ["e", "f", "g", "a"])
        XCTAssertEqual(BadgeReadPlan.nextBatch(in: ids.filter { $0 != "d" }, after: "d"), ["e", "f", "g", "a"])
        XCTAssertEqual(BadgeReadPlan.nextBatch(in: [], after: "d"), [])
    }

    func testEmptyBundleListPausesBeforeEverything() {
        // 읽을 앱이 없으면 캐시 재구축도 생략하여 AX 조회 차단.
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(bundleIDs: [], hasCache: false, rewalkRequested: true)),
            .pause
        )
    }

    func testHiddenTaskbarPausesBeforeEverything() {
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(taskbarVisible: false, hasCache: false, rewalkRequested: true)),
            .pause
        )
    }

    func testMissingCacheWalks() {
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(hasCache: false)),
            .fullWalk(.noCache)
        )
    }

    func testRequestedRewalkWalks() {
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(rewalkRequested: true)),
            .fullWalk(.rewalkRequested)
        )
    }

    func testSelfHealBoundaryIsInclusive() {
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(cacheAgeSeconds: BadgeReadPlan.defaultFullWalkInterval)),
            .fullWalk(.selfHealDue)
        )
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(cacheAgeSeconds: BadgeReadPlan.defaultFullWalkInterval - 0.001)),
            .targeted(["com.tencent.xinWeChat"])
        )
    }

    func testQuietTickReadsTargetedBundleSet() {
        XCTAssertEqual(
            BadgeReadPlan.verdict(input(bundleIDs: ["a", "b"])),
            .targeted(["a", "b"])
        )
    }
}
