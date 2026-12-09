import CoreGraphics
import XCTest

final class FullscreenIntentDecisionTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testGreenButtonAcceptsExactHitAndIgnoresNonModifierFlags() {
        let snapshot = makeSnapshot()
        let request = FullscreenIntentDecision.greenButtonRequest(
            location: CGPoint(x: 120, y: 110),
            flags: [.maskAlphaShift, .maskNonCoalesced],
            snapshot: snapshot
        )
        XCTAssertEqual(request?.source, .greenButton)
        XCTAssertEqual(request?.focusedWindowID, snapshot.focusedWindowID)
    }

    func testGreenButtonRejectsModifiersCapabilityAndContextMismatches() {
        let point = CGPoint(x: 120, y: 110)
        for modifier: CGEventFlags in [
            .maskControl, .maskCommand, .maskAlternate, .maskShift,
            .maskSecondaryFn, .maskHelp, .maskNumericPad,
        ] {
            XCTAssertNil(
                FullscreenIntentDecision.greenButtonRequest(
                    location: point,
                    flags: modifier,
                    snapshot: makeSnapshot()
                )
            )
        }
        XCTAssertNil(
            FullscreenIntentDecision.greenButtonRequest(
                location: CGPoint(x: 200, y: 200),
                flags: [],
                snapshot: makeSnapshot()
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.greenButtonRequest(
                location: point,
                flags: [],
                snapshot: makeSnapshot(buttonEnabled: false)
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.greenButtonRequest(
                location: point,
                flags: [],
                snapshot: makeSnapshot(isFullscreen: true)
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.greenButtonRequest(
                location: point,
                flags: [],
                snapshot: makeSnapshot(panelScreens: [])
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.greenButtonRequest(
                location: point,
                flags: [],
                snapshot: makeSnapshot(panelScreens: [CGRect(x: 1512, y: 0, width: 1920, height: 1080)])
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.greenButtonRequest(
                location: point,
                flags: [],
                snapshot: nil
            )
        )
    }

    func testShortcutAcceptsExactControlCommandAndCapsLock() {
        let request = FullscreenIntentDecision.shortcutRequest(
            keyCode: FullscreenIntentDecision.ansiFKeyCode,
            flags: [.maskControl, .maskCommand, .maskAlphaShift, .maskNonCoalesced],
            isRepeat: false,
            snapshot: makeSnapshot()
        )
        XCTAssertEqual(request?.source, .keyboardShortcut)
    }

    func testShortcutRejectsExtraModifiersRepeatWrongKeyAndMissingCapability() {
        for flags: CGEventFlags in [
            [.maskControl, .maskCommand, .maskAlternate],
            [.maskControl, .maskCommand, .maskShift],
            [.maskControl, .maskCommand, .maskSecondaryFn],
            [.maskControl, .maskCommand, .maskHelp],
            [.maskControl, .maskCommand, .maskNumericPad],
            [.maskCommand],
        ] {
            XCTAssertNil(
                FullscreenIntentDecision.shortcutRequest(
                    keyCode: FullscreenIntentDecision.ansiFKeyCode,
                    flags: flags,
                    isRepeat: false,
                    snapshot: makeSnapshot()
                )
            )
        }
        XCTAssertNil(
            FullscreenIntentDecision.shortcutRequest(
                keyCode: FullscreenIntentDecision.ansiFKeyCode,
                flags: [.maskControl, .maskCommand],
                isRepeat: true,
                snapshot: makeSnapshot()
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.shortcutRequest(
                keyCode: 4,
                flags: [.maskControl, .maskCommand],
                isRepeat: false,
                snapshot: makeSnapshot()
            )
        )
        XCTAssertNil(
            FullscreenIntentDecision.shortcutRequest(
                keyCode: FullscreenIntentDecision.ansiFKeyCode,
                flags: [.maskControl, .maskCommand],
                isRepeat: false,
                snapshot: makeSnapshot(buttonEnabled: false)
            )
        )
    }

    func testSettingAndEnvironmentMustBothEnableMonitor() {
        XCTAssertTrue(FullscreenIntentDecision.isEnabled(settingEnabled: true, environment: [:]))
        XCTAssertFalse(
            FullscreenIntentDecision.isEnabled(
                settingEnabled: true,
                environment: ["DOCK_FULLSCREEN_INTENT": "0"]
            )
        )
        XCTAssertFalse(FullscreenIntentDecision.isEnabled(settingEnabled: false, environment: [:]))
    }

    func testStaleAXRefreshAndForegroundPIDSwitchCannotReplaceCache() {
        XCTAssertTrue(
            FullscreenIntentCacheDecision.shouldApplyRefresh(
                started: true,
                expectedObservation: 4,
                currentObservation: 4,
                expectedCache: 7,
                currentCache: 7,
                requestedPID: 123,
                activePID: 123
            )
        )
        XCTAssertFalse(
            FullscreenIntentCacheDecision.shouldApplyRefresh(
                started: true,
                expectedObservation: 4,
                currentObservation: 5,
                expectedCache: 7,
                currentCache: 7,
                requestedPID: 123,
                activePID: 123
            )
        )
        XCTAssertFalse(
            FullscreenIntentCacheDecision.shouldApplyRefresh(
                started: true,
                expectedObservation: 4,
                currentObservation: 4,
                expectedCache: 7,
                currentCache: 8,
                requestedPID: 123,
                activePID: 123
            )
        )
        XCTAssertFalse(
            FullscreenIntentCacheDecision.shouldApplyRefresh(
                started: true,
                expectedObservation: 4,
                currentObservation: 4,
                expectedCache: 7,
                currentCache: 7,
                requestedPID: 123,
                activePID: 124
            )
        )
    }

    func testRequestMustMatchCurrentPIDWindowScreenAndCacheGeneration() {
        let snapshot = makeSnapshot()
        let request = FullscreenIntentDecision.shortcutRequest(
            keyCode: FullscreenIntentDecision.ansiFKeyCode,
            flags: [.maskControl, .maskCommand],
            isRepeat: false,
            snapshot: snapshot
        )!
        XCTAssertTrue(
            FullscreenIntentCacheDecision.isCurrentRequest(
                request,
                snapshot: snapshot,
                activePID: snapshot.pid,
                started: true
            )
        )
        XCTAssertFalse(
            FullscreenIntentCacheDecision.isCurrentRequest(
                request,
                snapshot: makeSnapshot(generation: 10),
                activePID: snapshot.pid,
                started: true
            )
        )
        XCTAssertFalse(
            FullscreenIntentCacheDecision.isCurrentRequest(
                request,
                snapshot: makeSnapshot(focusedWindowID: 999),
                activePID: snapshot.pid,
                started: true
            )
        )
        XCTAssertFalse(
            FullscreenIntentCacheDecision.isCurrentRequest(
                request,
                snapshot: snapshot,
                activePID: 124,
                started: true
            )
        )
    }

    func testRefreshCoalescerCollapsesBurstIntoOneTrailingRefresh() {
        var coalescer = FullscreenIntentRefreshCoalescer()
        let first = coalescer.request()!
        XCTAssertNil(coalescer.request())
        XCTAssertNil(coalescer.request())
        XCTAssertTrue(coalescer.needsTrailingRefresh)

        guard case let .start(second) = coalescer.complete(token: first) else {
            return XCTFail("burst must schedule exactly one trailing refresh")
        }
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(coalescer.needsTrailingRefresh)
        XCTAssertEqual(coalescer.complete(token: first), .ignored)
        XCTAssertEqual(coalescer.complete(token: second), .idle)
        XCTAssertNil(coalescer.activeToken)
    }

    func testRefreshCoalescerResetInvalidatesOldCompletion() {
        var coalescer = FullscreenIntentRefreshCoalescer()
        let old = coalescer.request()!
        coalescer.reset()
        let current = coalescer.request()!

        XCTAssertEqual(coalescer.complete(token: old), .ignored)
        XCTAssertEqual(coalescer.activeToken, current)
        XCTAssertEqual(coalescer.complete(token: current), .idle)
    }

    func testUserDisabledTapStaysOffAfterLaterTimeout() {
        var policy = FullscreenEventTapRecoveryPolicy()
        XCTAssertFalse(policy.recordDisable(.tapDisabledByUserInput, at: 0))
        XCTAssertFalse(policy.recordDisable(.tapDisabledByTimeout, at: 65))
    }

    func testTapRecoveryFusesOnFourthDisableWithinWindow() {
        var policy = FullscreenEventTapRecoveryPolicy()
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 0))
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 1))
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 2))
        XCTAssertFalse(policy.recordDisable(.tapDisabledByTimeout, at: 3))
        XCTAssertTrue(policy.isFused)
        XCTAssertFalse(policy.recordDisable(.tapDisabledByTimeout, at: 64))
    }

    func testTapRecoveryDropsOldEpisodesOutsideWindow() {
        var policy = FullscreenEventTapRecoveryPolicy()
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 0))
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 1))
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 61))
        XCTAssertTrue(policy.recordDisable(.tapDisabledByTimeout, at: 62))
        XCTAssertFalse(policy.isFused)
    }

    func testLateHandoffCannotBeginAfterCancellation() {
        let gate = FullscreenIntentHandoffGate()
        XCTAssertTrue(gate.cancelIfPending())
        XCTAssertFalse(gate.beginExecution())
        XCTAssertEqual(gate.currentState, .cancelled)
    }

    func testExecutingHandoffCompletesAndCannotBeCancelled() {
        let gate = FullscreenIntentHandoffGate()
        XCTAssertTrue(gate.beginExecution())
        XCTAssertFalse(gate.cancelIfPending())
        gate.complete()
        XCTAssertEqual(gate.currentState, .completed)
    }

    // MARK: - Control과 방향키로 데스크톱 전환

    /// 물리 방향키에 기본 포함되는 Fn·숫자 키패드·nonCoalesced 플래그는 추가 수정 키에서 제외.
    /// Control+방향키 입력을 일반 단축키 정규화로 잘못 거부하는 회귀 방지.
    func testPhysicalArrowIntrinsicFlagsDoNotBlockTheMatch() {
        let physicalControlLeft: CGEventFlags = [
            .maskControl, .maskSecondaryFn, .maskNumericPad, .maskNonCoalesced,
        ]
        XCTAssertTrue(
            FullscreenSpaceSwitchDecision.isSpaceSwitchArrow(
                keyCode: FullscreenSpaceSwitchDecision.leftArrowKeyCode,
                flags: physicalControlLeft,
                isRepeat: false
            )
        )
        XCTAssertTrue(
            FullscreenSpaceSwitchDecision.isSpaceSwitchArrow(
                keyCode: FullscreenSpaceSwitchDecision.rightArrowKeyCode,
                flags: physicalControlLeft,
                isRepeat: false
            )
        )
    }

    func testSpaceSwitchArrowRejectsEveryOtherShape() {
        let intrinsic: CGEventFlags = [.maskSecondaryFn, .maskNumericPad, .maskNonCoalesced]
        // Control 없는 방향키는 Space 전환에서 제외.
        XCTAssertFalse(
            FullscreenSpaceSwitchDecision.isSpaceSwitchArrow(
                keyCode: FullscreenSpaceSwitchDecision.leftArrowKeyCode,
                flags: intrinsic,
                isRepeat: false
            )
        )
        // 다른 수정 키를 함께 누른 조합은 제외.
        for extra: CGEventFlags in [.maskCommand, .maskAlternate, .maskShift, .maskHelp] {
            XCTAssertFalse(
                FullscreenSpaceSwitchDecision.isSpaceSwitchArrow(
                    keyCode: FullscreenSpaceSwitchDecision.leftArrowKeyCode,
                    flags: intrinsic.union([.maskControl]).union(extra),
                    isRepeat: false
                ),
                "추가 수정 키 \(extra)가 있으면 Space 전환을 허용하지 않는다"
            )
        }
        // 위·아래 방향키는 좌우 Space 전환에서 제외.
        for keyCode in [CGKeyCode(125), CGKeyCode(126)] {
            XCTAssertFalse(
                FullscreenSpaceSwitchDecision.isSpaceSwitchArrow(
                    keyCode: keyCode,
                    flags: intrinsic.union([.maskControl]),
                    isRepeat: false
                )
            )
        }
        // 길게 누르기로 반복 전달된 키 이벤트는 추가 요청에서 제외.
        XCTAssertFalse(
            FullscreenSpaceSwitchDecision.isSpaceSwitchArrow(
                keyCode: FullscreenSpaceSwitchDecision.rightArrowKeyCode,
                flags: intrinsic.union([.maskControl]),
                isRepeat: true
            )
        )
    }

    func testArrowDirectionMapsKeyCodes() {
        let physical: CGEventFlags = [.maskControl, .maskSecondaryFn, .maskNumericPad, .maskNonCoalesced]
        XCTAssertEqual(
            FullscreenSpaceSwitchDecision.arrowDirection(
                keyCode: FullscreenSpaceSwitchDecision.leftArrowKeyCode,
                flags: physical,
                isRepeat: false
            ),
            .left
        )
        XCTAssertEqual(
            FullscreenSpaceSwitchDecision.arrowDirection(
                keyCode: FullscreenSpaceSwitchDecision.rightArrowKeyCode,
                flags: physical,
                isRepeat: false
            ),
            .right
        )
    }

    // MARK: - 인접 데스크톱의 전체 화면 여부 확인

    private func layout(current: Int, fullscreen: Set<Int> = [3]) -> SpaceLayoutSnapshot {
        SpaceLayoutSnapshot(
            orderedSpaceIDs: [1, 2, 3, 4],
            fullscreenSpaceIDs: fullscreen,
            currentSpaceID: current
        )
    }

    func testNeighborGateOnlyOpensTowardAFullscreenSpace() {
        // 전체 화면 Space 3으로 이동하는 2→오른쪽과 4→왼쪽만 허용.
        XCTAssertTrue(layout(current: 2).neighborIsFullscreen(.right))
        XCTAssertFalse(layout(current: 2).neighborIsFullscreen(.left))
        XCTAssertTrue(layout(current: 4).neighborIsFullscreen(.left))
        XCTAssertFalse(layout(current: 4).neighborIsFullscreen(.right))
        // 일반 데스크톱 사이의 이동은 작업표시줄을 미리 숨기지 않음.
        XCTAssertFalse(layout(current: 1, fullscreen: []).hasAnyFullscreenNeighbor)
    }

    func testNeighborGateHandlesEdgesAndUnknownCurrentSpace() {
        XCTAssertFalse(layout(current: 1).neighborIsFullscreen(.left))  // 첫 Space에는 왼쪽 이웃 없음.
        XCTAssertFalse(layout(current: 4).neighborIsFullscreen(.right))  // 마지막 Space에는 오른쪽 이웃 없음.
        XCTAssertFalse(layout(current: 99).hasAnyFullscreenNeighbor)  // 현재 Space가 목록에 없음.
    }

    // 이미 전체 화면 Space에 있으면 선행 숨김 예측 없이 기존 전체 화면 유지 경로 사용.
    func testGateNeverOpensWhileStandingInAFullscreenSpace() {
        // 전체 화면 Space에서 일반 데스크톱으로 이동할 때는 예측하지 않음.
        XCTAssertFalse(layout(current: 3).neighborIsFullscreen(.left))
        XCTAssertFalse(layout(current: 3).neighborIsFullscreen(.right))
        XCTAssertFalse(layout(current: 3).hasAnyFullscreenNeighbor)
        // 전체 화면 Space 사이의 이동도 예측하지 않음.
        XCTAssertFalse(layout(current: 3, fullscreen: [3, 4]).neighborIsFullscreen(.right))
        // 일반 데스크톱에서 전체 화면으로 진입하는 예측은 유지.
        XCTAssertTrue(layout(current: 2).neighborIsFullscreen(.right))
    }

    // MARK: - 세 손가락 가로 쓸어넘기기

    /// 자연스러운 스크롤에서는 손가락을 왼쪽으로 밀면 오른쪽 Space로 이동.
    func testSwipeDirectionFollowsNaturalScrollingSetting() {
        var tracker = SpaceSwipeTracker()
        XCTAssertNil(tracker.consume(touches: 3, x: 0.5, y: 0.5, at: 0, naturalScrolling: true))
        XCTAssertEqual(
            tracker.consume(touches: 3, x: 0.3, y: 0.5, at: 0, naturalScrolling: true),
            .right
        )
        tracker.reset()
        XCTAssertNil(tracker.consume(touches: 3, x: 0.5, y: 0.5, at: 0, naturalScrolling: false))
        XCTAssertEqual(
            tracker.consume(touches: 3, x: 0.3, y: 0.5, at: 0, naturalScrolling: false),
            .left
        )
    }

    /// Mission Control의 세 손가락 수직 동작에서 작은 수평 흔들림이 있어도 요청 차단.
    func testVerticalThreeFingerSwipeNeverFires() {
        var tracker = SpaceSwipeTracker()
        _ = tracker.consume(touches: 3, x: 0.50, y: 0.50, at: 0, naturalScrolling: true)
        // 수평 0.055보다 수직 0.267이 큰 입력은 수평 동작에서 제외.
        XCTAssertNil(tracker.consume(touches: 3, x: 0.555, y: 0.767, at: 0, naturalScrolling: true))
    }

    func testSwipeNeedsThreeFingersAndResetsWhenFingersLift() {
        var tracker = SpaceSwipeTracker()
        // 두 손가락 입력은 수평 이동이 커도 제외.
        _ = tracker.consume(touches: 2, x: 0.5, y: 0.5, at: 0, naturalScrolling: true)
        XCTAssertNil(tracker.consume(touches: 2, x: 0.1, y: 0.5, at: 0, naturalScrolling: true))
        // 손가락 수가 세 개 아래로 줄면 기준점을 초기화해 다음 동작과 이동량을 합산하지 않음.
        _ = tracker.consume(touches: 3, x: 0.5, y: 0.5, at: 0, naturalScrolling: true)
        _ = tracker.consume(touches: 0, x: 0.0, y: 0.0, at: 0, naturalScrolling: true)
        XCTAssertNil(tracker.consume(touches: 3, x: 0.1, y: 0.5, at: 0, naturalScrolling: true))
    }

    func testSwipeFiresOnlyOncePerBurst() {
        var tracker = SpaceSwipeTracker()
        _ = tracker.consume(touches: 3, x: 0.6, y: 0.5, at: 0, naturalScrolling: true)
        XCTAssertEqual(tracker.consume(touches: 3, x: 0.4, y: 0.5, at: 0, naturalScrolling: true), .right)
        XCTAssertNil(tracker.consume(touches: 3, x: 0.2, y: 0.5, at: 0, naturalScrolling: true))
        XCTAssertNil(tracker.consume(touches: 3, x: 0.9, y: 0.5, at: 0, naturalScrolling: true))
    }

    private func makeSnapshot(
        generation: UInt64 = 9,
        focusedWindowID: CGWindowID = 456,
        buttonEnabled: Bool = true,
        isFullscreen: Bool = false,
        panelScreens: [CGRect] = [CGRect(x: 0, y: 0, width: 1512, height: 982)]
    ) -> FullscreenIntentSnapshot {
        FullscreenIntentSnapshot(
            generation: generation,
            pid: 123,
            focusedWindowID: focusedWindowID,
            buttonFrame: CGRect(x: 100, y: 100, width: 40, height: 20),
            windowFrame: CGRect(x: 80, y: 80, width: 900, height: 700),
            screenCGFrame: screen,
            panelScreenCGFrames: panelScreens,
            isFullscreen: isFullscreen,
            buttonEnabled: buttonEnabled
        )
    }

    // MARK: - 여러 디스플레이

    /// 모든 화면 모드에서는 포커스 창의 화면이 패널 화면 집합에 있으면 요청 허용.
    func testGreenButtonRequestFiresWhenScreenIsAnyPanelScreen() {
        let other = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        let request = FullscreenIntentDecision.greenButtonRequest(
            location: CGPoint(x: 110, y: 110),
            flags: [],
            snapshot: makeSnapshot(panelScreens: [other, screen])
        )
        XCTAssertNotNil(request)
    }

    private func layout(current: Int, ordered: [Int], fullscreen: Set<Int>) -> SpaceLayoutSnapshot {
        SpaceLayoutSnapshot(orderedSpaceIDs: ordered, fullscreenSpaceIDs: fullscreen, currentSpaceID: current)
    }

    func testSpaceLayoutDirectoryLocatesDisplayUnderPointAndArrowTarget() {
        let a = SpaceLayoutDirectory.Entry(
            displayUUID: "A",
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            layout: layout(current: 1, ordered: [1, 2], fullscreen: [])
        )
        let b = SpaceLayoutDirectory.Entry(
            displayUUID: "B",
            appKitFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            layout: layout(current: 3, ordered: [3, 4], fullscreen: [4])
        )
        let directory = SpaceLayoutDirectory(entries: [a, b])
        XCTAssertTrue(directory.hasAnyFullscreenNeighbor)
        XCTAssertEqual(directory.entry(containing: CGPoint(x: 100, y: 100))?.displayUUID, "A")
        XCTAssertEqual(directory.entry(containing: CGPoint(x: 2000, y: 100))?.displayUUID, "B")
        XCTAssertNil(directory.entry(containing: CGPoint(x: -5, y: 5)))
        XCTAssertEqual(directory.displays(withFullscreenNeighbor: .right).map(\.displayUUID), ["B"])
        // 후보가 B 하나면 포인터가 A에 있어도 B 선택.
        XCTAssertEqual(directory.arrowTarget(.right, mouseLocation: CGPoint(x: 100, y: 100))?.displayUUID, "B")
        XCTAssertNil(directory.arrowTarget(.left, mouseLocation: CGPoint(x: 100, y: 100)))
    }

    func testSpaceLayoutDirectoryArrowTargetPrefersMouseDisplayAmongCandidates() {
        let a = SpaceLayoutDirectory.Entry(
            displayUUID: "A",
            appKitFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            layout: layout(current: 1, ordered: [1, 2], fullscreen: [2])
        )
        let b = SpaceLayoutDirectory.Entry(
            displayUUID: "B",
            appKitFrame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
            layout: layout(current: 3, ordered: [3, 4], fullscreen: [4])
        )
        let directory = SpaceLayoutDirectory(entries: [a, b])
        XCTAssertEqual(directory.arrowTarget(.right, mouseLocation: CGPoint(x: 2000, y: 50))?.displayUUID, "B")
        XCTAssertEqual(directory.arrowTarget(.right, mouseLocation: CGPoint(x: 10, y: 50))?.displayUUID, "A")
        // 포인터가 후보 화면에 없으면 첫 번째 후보 선택.
        XCTAssertEqual(directory.arrowTarget(.right, mouseLocation: CGPoint(x: -100, y: -100))?.displayUUID, "A")
    }
}
