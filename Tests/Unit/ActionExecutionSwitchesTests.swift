import ApplicationServices
import XCTest

final class ActionExecutionSwitchesTests: XCTestCase {
    func testFastHandleMetadataPreservesSnapshotTarget() {
        let bounds = CGRect(x: 10, y: 20, width: 900, height: 700)
        let rawHandle = AXWindowHandle(
            pid: 42,
            title: nil,
            bounds: nil,
            element: AXUIElementCreateApplication(42)
        )
        let handle = AccessibilityWindowActionExecutor.fastHandle(
            from: rawHandle,
            target: .init(pid: 42, title: "Project Window", bounds: bounds)
        )

        XCTAssertEqual(handle.pid, 42)
        XCTAssertEqual(handle.title, "Project Window")
        XCTAssertEqual(handle.bounds, bounds)
    }

    func testTargetMetadataSelectsOneWindowWhileMissingMetadataStaysAmbiguous() {
        let targetBounds = CGRect(x: 10, y: 20, width: 900, height: 700)
        let candidates = [
            AXWindowMatchPolicy.Candidate(
                title: "Project Window",
                bounds: CGRect(x: 1000, y: 20, width: 900, height: 700)
            ),
            AXWindowMatchPolicy.Candidate(title: "Project Window", bounds: targetBounds),
        ]

        XCTAssertEqual(
            AXWindowMatchPolicy.uniqueBestMatchIndex(
                targetTitle: "Project Window",
                targetBounds: targetBounds,
                candidates: candidates
            ),
            1
        )
        XCTAssertNil(
            AXWindowMatchPolicy.uniqueBestMatchIndex(
                targetTitle: nil,
                targetBounds: nil,
                candidates: candidates
            )
        )
    }

    func testMinimizeAfterUnhideRequiresTheOriginalWindowLikeClose() {
        let requiredID = WindowHandleCapturePlan.requiredCGWindowID
        XCTAssertEqual(requiredID(.minimizeWindow, true, 7), 7)
        XCTAssertNil(requiredID(.minimizeWindow, false, 7))
        XCTAssertNil(requiredID(.activateWindow, true, 7))
        XCTAssertEqual(requiredID(.closeWindow, true, 7), 7)
        XCTAssertEqual(requiredID(.closeWindow, false, 7), 7)
    }

    func testRequiredCGWindowIDRejectsMatchingMetadataFromAnotherOrUnreadWindow() {
        let bounds = CGRect(x: 10, y: 20, width: 900, height: 700)
        let candidateIDs: [CGWindowID?] = [8, nil]
        for candidateID in candidateIDs {
            let candidates = [
                AXWindowMatchPolicy.Candidate(title: "Project Window", bounds: bounds, cgWindowID: candidateID)
            ]

            XCTAssertEqual(
                AXWindowMatchPolicy.uniqueBestMatchIndex(
                    targetTitle: "Project Window",
                    targetBounds: bounds,
                    candidates: candidates
                ),
                0
            )
            XCTAssertNil(
                AXWindowMatchPolicy.uniqueBestMatchIndex(
                    targetTitle: "Project Window",
                    targetBounds: bounds,
                    requiredCGWindowID: 7,
                    candidates: candidates
                )
            )
        }
    }

    func testRequiredCGWindowIDSelectsOnlyOriginalWindowAmongIdenticalMetadata() {
        let bounds = CGRect(x: 10, y: 20, width: 900, height: 700)
        let candidates = [
            AXWindowMatchPolicy.Candidate(title: "Project Window", bounds: bounds, cgWindowID: 8),
            AXWindowMatchPolicy.Candidate(title: "Project Window", bounds: bounds, cgWindowID: 7),
            AXWindowMatchPolicy.Candidate(title: "Project Window", bounds: bounds, cgWindowID: nil),
        ]

        XCTAssertEqual(
            AXWindowMatchPolicy.uniqueBestMatchIndex(
                targetTitle: "Project Window",
                targetBounds: bounds,
                requiredCGWindowID: 7,
                candidates: candidates
            ),
            1
        )
    }

    func testDefaultsUseFastHandleAndDisableDiagnosticsAndMinimizeFallback() {
        let switches = ActionExecutionSwitches(environment: [:])

        XCTAssertTrue(switches.fastWindowHandleEnabled)
        XCTAssertFalse(switches.chipProbeEnabled)
        XCTAssertFalse(switches.minimizeAppFallbackEnabled)
    }

    func testCompatibilityKillSwitchesAreDirectional() {
        let switches = ActionExecutionSwitches(environment: [
            "DOCK_FAST_WINDOW_HANDLE": "0",
            "DOCK_CHIP_PROBE": "1",
            "DOCK_MINIMIZE_APP_FALLBACK": "1",
        ])

        XCTAssertFalse(switches.fastWindowHandleEnabled)
        XCTAssertTrue(switches.chipProbeEnabled)
        XCTAssertTrue(switches.minimizeAppFallbackEnabled)
    }

    func testFastHandleHitSkipsFallback() {
        var fastCalls = 0
        var fallbackCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: false,
            fastEnabled: true,
            cgWindowID: 7,
            justUnhid: false,
            cached: { _ in nil },
            fast: { _ in
                fastCalls += 1
                return "fast"
            },
            fallback: {
                fallbackCalls += 1
                return "fallback"
            }
        )

        XCTAssertEqual(result, "fast")
        XCTAssertEqual(fastCalls, 1)
        XCTAssertEqual(fallbackCalls, 0)
    }

    func testFastHandleMissFallsBackExactlyOnce() {
        var fastCalls = 0
        var fallbackCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: false,
            fastEnabled: true,
            cgWindowID: 7,
            justUnhid: false,
            cached: { _ in nil },
            fast: { _ in
                fastCalls += 1
                return nil
            },
            fallback: {
                fallbackCalls += 1
                return "fallback"
            }
        )

        XCTAssertEqual(result, "fallback")
        XCTAssertEqual(fastCalls, 1)
        XCTAssertEqual(fallbackCalls, 1)
    }

    // MARK: - 캐시된 AX 핸들 우선 조회

    func testCachedHandleHitSkipsBothSlowerTiers() {
        var cachedCalls = 0
        var fastCalls = 0
        var fallbackCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: true,
            fastEnabled: true,
            cgWindowID: 7,
            justUnhid: false,
            cached: { _ in
                cachedCalls += 1
                return "cached"
            },
            fast: { _ in
                fastCalls += 1
                return "fast"
            },
            fallback: {
                fallbackCalls += 1
                return "fallback"
            }
        )

        XCTAssertEqual(result, "cached")
        XCTAssertEqual(cachedCalls, 1)
        XCTAssertEqual(fastCalls, 0)
        XCTAssertEqual(fallbackCalls, 0)
    }

    func testCachedHandleMissFallsThroughToFastThenFallback() {
        var cachedCalls = 0
        var fastCalls = 0
        var fallbackCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: true,
            fastEnabled: true,
            cgWindowID: 7,
            justUnhid: false,
            cached: { _ in
                cachedCalls += 1
                return nil
            },
            fast: { _ in
                fastCalls += 1
                return nil
            },
            fallback: {
                fallbackCalls += 1
                return "fallback"
            }
        )

        XCTAssertEqual(result, "fallback")
        XCTAssertEqual(cachedCalls, 1)
        XCTAssertEqual(fastCalls, 1)
        XCTAssertEqual(fallbackCalls, 1)
    }

    /// 숨김 해제 직후에는 전환 중이거나 숨기기 전의 AX 요소를 피하도록 캐시·빠른 조회 모두 제외.
    func testJustUnhidSkipsCachedAndFastTiers() {
        var cachedCalls = 0
        var fastCalls = 0
        var fallbackCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: true,
            fastEnabled: true,
            cgWindowID: 7,
            justUnhid: true,
            cached: { _ in
                cachedCalls += 1
                return "cached"
            },
            fast: { _ in
                fastCalls += 1
                return "fast"
            },
            fallback: {
                fallbackCalls += 1
                return "fallback"
            }
        )

        XCTAssertEqual(result, "fallback")
        XCTAssertEqual(cachedCalls, 0)
        XCTAssertEqual(fastCalls, 0)
        XCTAssertEqual(fallbackCalls, 1)
    }

    /// 캐시를 끄면 빠른 조회와 전체 조회의 두 단계만 사용.
    func testCacheDisabledRestoresPreviousTwoTierBehaviour() {
        var cachedCalls = 0
        var fastCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: false,
            fastEnabled: true,
            cgWindowID: 7,
            justUnhid: false,
            cached: { _ in
                cachedCalls += 1
                return "cached"
            },
            fast: { _ in
                fastCalls += 1
                return "fast"
            },
            fallback: { "fallback" }
        )

        XCTAssertEqual(result, "fast")
        XCTAssertEqual(cachedCalls, 0)
        XCTAssertEqual(fastCalls, 1)
    }

    func testNoCGWindowIDGoesStraightToFallback() {
        var cachedCalls = 0
        var fastCalls = 0
        let result: String? = WindowHandleCapturePlan.capture(
            cachedEnabled: true,
            fastEnabled: true,
            cgWindowID: nil,
            justUnhid: false,
            cached: { _ in
                cachedCalls += 1
                return "cached"
            },
            fast: { _ in
                fastCalls += 1
                return "fast"
            },
            fallback: { "fallback" }
        )

        XCTAssertEqual(result, "fallback")
        XCTAssertEqual(cachedCalls, 0)
        XCTAssertEqual(fastCalls, 0)
    }

    func testMinimizeCaptureFailureDoesNotUseAppFallbackByDefault() {
        XCTAssertFalse(
            WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                requestKind: .minimizeWindow,
                isFinderWindow: false,
                minimizeAppFallbackEnabled: false,
                knownMinimized: false
            )
        )
        XCTAssertTrue(
            WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                requestKind: .minimizeWindow,
                isFinderWindow: false,
                minimizeAppFallbackEnabled: true,
                knownMinimized: false
            )
        )
        XCTAssertTrue(
            WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                requestKind: .activateWindow,
                isFinderWindow: false,
                minimizeAppFallbackEnabled: false,
                knownMinimized: false
            )
        )
    }

    /// 최소화된 창의 복원 실패를 앱 활성화로 대체하지 않음.
    /// 앱 수준 복구는 대상 대신 첫 번째 보이는 창을 올리므로 최소화 대기 설정과 무관하게 금지.
    func testKnownMinimizedActivateNeverUsesAppFallback() {
        XCTAssertFalse(
            WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                requestKind: .activateWindow,
                isFinderWindow: false,
                minimizeAppFallbackEnabled: false,
                knownMinimized: true
            )
        )
        // 최소화 요청의 앱 수준 대체 설정은 대상의 기존 최소화 상태와 독립.
        XCTAssertTrue(
            WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                requestKind: .minimizeWindow,
                isFinderWindow: false,
                minimizeAppFallbackEnabled: true,
                knownMinimized: true
            )
        )
        // Finder의 앱 수준 대체 금지 우선.
        XCTAssertFalse(
            WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                requestKind: .activateWindow,
                isFinderWindow: true,
                minimizeAppFallbackEnabled: false,
                knownMinimized: true
            )
        )
    }
}
