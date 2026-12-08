import CoreGraphics
import XCTest

/// CG 전체 목록 재사용의 선행 조건·탐색 결과·기능 해제 분기 검증.
final class CGSnapshotReuseDecisionTests: XCTestCase {
    private func input(
        reuseEnabled: Bool = true,
        hasCache: Bool = true,
        cachedCaptureFailed: Bool = false,
        cacheAge: TimeInterval = 0.5,
        generationMatches: Bool = true,
        hasAbsenceClock: Bool = false,
        hasPhantomCandidate: Bool = false,
        observerActive: Bool = true
    ) -> CGSnapshotReuseDecision.Input {
        CGSnapshotReuseDecision.Input(
            reuseEnabled: reuseEnabled,
            hasCache: hasCache,
            cachedCaptureFailed: cachedCaptureFailed,
            cacheAge: cacheAge,
            generationMatches: generationMatches,
            hasAbsenceClock: hasAbsenceClock,
            hasPhantomCandidate: hasPhantomCandidate,
            observerActive: observerActive
        )
    }

    func testAllConditionsHeldProceedsToProbe() {
        XCTAssertEqual(CGSnapshotReuseDecision.preVerdict(input()), .probeThenCompare)
    }

    func testKillSwitchSkipsProbeEntirely() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(reuseEnabled: false)),
            .captureWithoutProbe
        )
    }

    func testNoCacheCapturesAndPrimes() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(hasCache: false)),
            .captureAndPrime(.noCache)
        )
    }

    func testFailedCachedCaptureNeverReused() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(cachedCaptureFailed: true)),
            .captureAndPrime(.cachedCaptureFailed)
        )
    }

    func testExpiredCacheCaptures() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(
                input(cacheAge: CGSnapshotReuseDecision.defaultMaxCacheAge)
            ),
            .captureAndPrime(.cacheExpired)
        )
    }

    func testNegativeAgeIsExpiredNotEternal() {
        // 주입한 단조 시계가 역행하면 캐시를 만료시켜 재사용 시간이 늘어나는 상황 차단.
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(cacheAge: -1)),
            .captureAndPrime(.cacheExpired)
        )
    }

    func testEventGenerationMismatchCaptures() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(generationMatches: false)),
            .captureAndPrime(.eventSinceCache)
        )
    }

    func testAbsenceClockForcesCapture() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(hasAbsenceClock: true)),
            .captureAndPrime(.absenceClockRunning)
        )
    }

    func testPhantomCandidateForcesCapture() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(hasPhantomCandidate: true)),
            .captureAndPrime(.phantomCandidate)
        )
    }

    func testInactiveObserverForcesCapture() {
        // AX 관찰자가 없으면 이벤트 세대를 신뢰할 수 없으므로 CG 목록 새로 조회.
        XCTAssertEqual(
            CGSnapshotReuseDecision.preVerdict(input(observerActive: false)),
            .captureAndPrime(.observerInactive)
        )
    }

    func testProbeMatchReuses() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.probeVerdict(probe: [1, 2, 3], cachedProbe: [1, 2, 3]),
            .reuse
        )
    }

    func testUnavailableProbeForcesFreshCaptureEvenIfCacheContainsNoVisibleWindow() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.probeVerdict(probe: nil, cachedProbe: []),
            .captureAndPrime(.probeUnavailable)
        )
        XCTAssertEqual(CGSnapshotReuseDecision.probeVerdict(probe: [], cachedProbe: []), .reuse)
    }

    func testProbeChangeCaptures() {
        XCTAssertEqual(
            CGSnapshotReuseDecision.probeVerdict(probe: [1, 2], cachedProbe: [1, 2, 3]),
            .captureAndPrime(.probeChanged)
        )
        XCTAssertEqual(
            CGSnapshotReuseDecision.probeVerdict(probe: [1, 2, 4], cachedProbe: [1, 2, 3]),
            .captureAndPrime(.probeChanged)
        )
    }

    func testCachedLayerVetoAppliesOnlyWhenAXListsACachedBelowLayerID() {
        XCTAssertTrue(
            CGSnapshotReuseDecision.cachedLayerVetoApplies(
                axWindowIDs: [1, 2],
                cachedBelowNormalLayerIDs: [2, 9]
            )
        )
        XCTAssertFalse(
            CGSnapshotReuseDecision.cachedLayerVetoApplies(
                axWindowIDs: [1, 2],
                cachedBelowNormalLayerIDs: [9]
            )
        )
        XCTAssertFalse(
            CGSnapshotReuseDecision.cachedLayerVetoApplies(
                axWindowIDs: [1, 2],
                cachedBelowNormalLayerIDs: []
            )
        )
    }
}
