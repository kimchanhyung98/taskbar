import CoreGraphics
import XCTest

final class WindowLiftAvoidanceTests: XCTestCase {
    private let onlyMaximized = WindowLiftAvoidance.Modes(maximized: true, tiles: false, general: false)
    private let maximizedAndTiles = WindowLiftAvoidance.Modes(maximized: true, tiles: true, general: false)
    private let onlyGeneral = WindowLiftAvoidance.Modes(maximized: false, tiles: false, general: true)
    let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 949)
    let geometry = WindowLiftAvoidance.Geometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
        visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 949),
        taskbarTop: 60
    )

    // MARK: - 창의 위치와 크기 보정

    func testFillsVisibleFrameUsesTwelvePointToleranceOnAllFourEdges() {
        XCTAssertTrue(geometry.fillsVisibleFrame(visibleFrame.insetBy(dx: 12, dy: 12)))
        XCTAssertFalse(geometry.fillsVisibleFrame(visibleFrame.insetBy(dx: 12.1, dy: 12)))
        XCTAssertFalse(
            geometry.fillsVisibleFrame(
                CGRect(x: 0, y: 0, width: visibleFrame.width, height: visibleFrame.height - 12.1)
            )
        )
    }

    func testAdjustedFrameRaisesOnlyBottomAndKeepsTopLeftAndWidth() throws {
        let adjusted = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))

        XCTAssertEqual(adjusted.minY, 62)
        XCTAssertEqual(adjusted.maxY, visibleFrame.maxY)
        XCTAssertEqual(adjusted.minX, visibleFrame.minX)
        XCTAssertEqual(adjusted.width, visibleFrame.width)
    }

    func testSideSystemDockReservationIsPreserved() throws {
        let sideDockGeometry = WindowLiftAvoidance.Geometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 90, y: 0, width: 1422, height: 949),
            taskbarTop: 60
        )
        let adjusted = try XCTUnwrap(sideDockGeometry.adjustedFrame(for: sideDockGeometry.visibleFrame))

        XCTAssertEqual(adjusted.minX, 90)
        XCTAssertEqual(adjusted.width, 1422)
        XCTAssertEqual(adjusted.minY, 62)
    }

    func testExistingBottomSystemDockReservationWinsOverTaskbarClearance() {
        let bottomDockGeometry = WindowLiftAvoidance.Geometry(
            screenFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 90, width: 1512, height: 859),
            taskbarTop: 60
        )

        XCTAssertNil(bottomDockGeometry.adjustedFrame(for: bottomDockGeometry.visibleFrame))
    }

    func testNegativeAndVerticallyStackedScreenGeometry() throws {
        let lowerScreenGeometry = WindowLiftAvoidance.Geometry(
            screenFrame: CGRect(x: -2408, y: -640, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -2408, y: -640, width: 1920, height: 1055),
            taskbarTop: -580
        )
        let adjusted = try XCTUnwrap(
            lowerScreenGeometry.adjustedFrame(for: lowerScreenGeometry.visibleFrame)
        )

        XCTAssertEqual(adjusted.minY, -578)
        XCTAssertEqual(adjusted.maxY, lowerScreenGeometry.visibleFrame.maxY)

        let upperAppKit = CGRect(x: -488, y: 982, width: 2560, height: 1440)
        let upperQuartz = WindowLiftAvoidance.quartzFrame(
            fromAppKit: upperAppKit,
            primaryScreenHeight: 982
        )
        XCTAssertEqual(upperQuartz, CGRect(x: -488, y: -1440, width: 2560, height: 1440))
        XCTAssertEqual(
            WindowLiftAvoidance.appKitFrame(fromQuartz: upperQuartz, primaryScreenHeight: 982),
            upperAppKit
        )
    }

    func testGeometryRejectsWindowOnAnotherScreen() {
        let otherScreenWindow = CGRect(x: 1600, y: 0, width: 1512, height: 949)
        XCTAssertFalse(geometry.fillsVisibleFrame(otherScreenWindow))
        XCTAssertNil(geometry.adjustedFrame(for: otherScreenWindow))
    }

    // MARK: - 화면 하단에 맞닿은 타일 창 판정

    /// macOS 27.0의 1920×1080 화면·30pt 메뉴 막대에서 측정한 타일 프레임의 AppKit 좌표.
    private let tileGeometry = WindowLiftAvoidance.Geometry(
        screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: CGRect(x: 0, y: 0, width: 1920, height: 1050),
        taskbarTop: 72
    )
    private let leftHalf = CGRect(x: 0, y: 0, width: 960, height: 1050)
    private let rightHalf = CGRect(x: 959, y: 0, width: 960, height: 1050)
    private let leftHalfWithMargins = CGRect(x: 8, y: 8, width: 948, height: 1034)

    func testSystemTilesThatReachTheBottomAreBottomDockedTiles() {
        XCTAssertTrue(tileGeometry.isBottomDockedTile(leftHalf))
        XCTAssertTrue(tileGeometry.isBottomDockedTile(rightHalf))
        XCTAssertTrue(tileGeometry.isBottomDockedTile(leftHalfWithMargins))
        XCTAssertTrue(tileGeometry.isBottomDockedTile(CGRect(x: 963, y: 8, width: 948, height: 1034)))
        // 여백이 없는 오른쪽 아래 사분면과 여백이 있는 사분면.
        XCTAssertTrue(tileGeometry.isBottomDockedTile(CGRect(x: 959, y: 0, width: 960, height: 525)))
        XCTAssertTrue(tileGeometry.isBottomDockedTile(CGRect(x: 963, y: 8, width: 948, height: 514)))
        // 아래쪽 절반과 좌우 변이 닿지 않는 전체 높이의 중앙 열.
        XCTAssertTrue(tileGeometry.isBottomDockedTile(CGRect(x: 0, y: 0, width: 1920, height: 525)))
        XCTAssertTrue(tileGeometry.isBottomDockedTile(CGRect(x: 480, y: 0, width: 960, height: 1050)))
    }

    func testWindowsThatAreNotBottomDockedTiles() {
        // 오른쪽 위 사분면은 아래 변이 작업 표시줄과 닿지 않음.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 959, y: 525, width: 960, height: 525)))
        // 화면 가장자리에 붙지 않은 일반 창.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 300, y: 200, width: 900, height: 600)))
        // 아래 변만 맞닿고 다른 변은 맞닿지 않은 창.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 300, y: 0, width: 900, height: 600)))
        // 왼쪽 아래에 놓였지만 최소 높이 또는 너비에 못 미치는 창.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 0, y: 0, width: 600, height: 300)))
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 0, y: 0, width: 400, height: 600)))
        // 표시 영역의 경계 밖으로 나간 창.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: -200, y: 0, width: 960, height: 1050)))
        // 대부분이 다른 화면에 걸친 창.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 1900, y: 0, width: 960, height: 1050)))
    }

    func testBottomDockedTileUsesTheTwelvePointDetectionTolerance() {
        XCTAssertTrue(tileGeometry.isBottomDockedTile(CGRect(x: 12, y: 12, width: 948, height: 1026)))
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 12, y: 12.1, width: 948, height: 1026)))
        // 아래 변은 맞닿지만 위·왼쪽 변이 허용 오차를 초과.
        XCTAssertFalse(tileGeometry.isBottomDockedTile(CGRect(x: 12.1, y: 0, width: 948, height: 1037.9)))
    }

    func testLiftTargetFrameRaisesOnlyTheBottomOfATile() throws {
        let target = try XCTUnwrap(tileGeometry.liftTargetFrame(for: leftHalf, modes: maximizedAndTiles))
        XCTAssertEqual(target, CGRect(x: 0, y: 74, width: 960, height: 976))

        let marginTarget = try XCTUnwrap(
            tileGeometry.liftTargetFrame(for: leftHalfWithMargins, modes: maximizedAndTiles)
        )
        XCTAssertEqual(marginTarget, CGRect(x: 8, y: 74, width: 948, height: 968))
    }

    func testTilesAreNotLiftedWhenTheKillSwitchIsOff() throws {
        XCTAssertFalse(tileGeometry.isLiftEligible(leftHalf, modes: onlyMaximized))
        XCTAssertNil(tileGeometry.liftTargetFrame(for: leftHalf, modes: onlyMaximized))

        let full = tileGeometry.visibleFrame
        XCTAssertTrue(tileGeometry.isLiftEligible(full, modes: onlyMaximized))
        XCTAssertEqual(
            tileGeometry.liftTargetFrame(for: full, modes: onlyMaximized),
            tileGeometry.adjustedFrame(for: full)
        )
        XCTAssertEqual(
            tileGeometry.liftTargetFrame(for: full, modes: maximizedAndTiles),
            tileGeometry.adjustedFrame(for: full)
        )
    }

    func testGeneralWindowOptionIsIndependentOfMaximizedAndTiledWindows() {
        let all = WindowLiftAvoidance.Modes(maximized: true, tiles: true, general: true)
        let centered = CGRect(x: 685, y: 55, width: 550, height: 580)

        XCTAssertEqual(tileGeometry.liftKind(for: centered, modes: onlyGeneral), .general)
        XCTAssertNil(tileGeometry.liftKind(for: centered, modes: maximizedAndTiles))
        XCTAssertNil(tileGeometry.liftKind(for: leftHalf, modes: onlyGeneral))
        XCTAssertNil(tileGeometry.liftKind(for: tileGeometry.visibleFrame, modes: onlyGeneral))
        XCTAssertEqual(tileGeometry.liftKind(for: centered, modes: all), .general)
        XCTAssertEqual(tileGeometry.liftKind(for: leftHalf, modes: all), .tile)
        XCTAssertEqual(tileGeometry.liftKind(for: tileGeometry.visibleFrame, modes: all), .maximized)
    }

    func testGeneralWindowShrinksOnlyForPositiveOverlapWithTheTaskbar() {
        let frame = CGRect(x: 420, y: 71.5, width: 400, height: 300)
        let adjusted = CGRect(x: 420, y: 74, width: 400, height: 297.5)
        XCTAssertEqual(tileGeometry.liftTargetFrame(for: frame, modes: onlyGeneral), adjusted)
        XCTAssertNil(tileGeometry.liftTargetFrame(for: frame.offsetBy(dx: 0, dy: 0.5), modes: onlyGeneral))
        XCTAssertNil(tileGeometry.liftTargetFrame(for: frame.offsetBy(dx: 0, dy: 1), modes: onlyGeneral))
        XCTAssertNil(tileGeometry.liftKind(for: CGRect(x: 400, y: 10, width: 400, height: 50), modes: onlyGeneral))
        XCTAssertNil(tileGeometry.liftKind(for: frame.offsetBy(dx: 1500, dy: 0), modes: onlyGeneral))
        XCTAssertNil(tileGeometry.liftKind(for: frame.offsetBy(dx: 0, dy: -400), modes: onlyGeneral))
    }

    func testGeneralWindowRespectsSystemReservationOnVerticallyStackedScreen() {
        let lower = WindowLiftAvoidance.Geometry(
            screenFrame: CGRect(x: -1920, y: -1080, width: 1920, height: 1080),
            visibleFrame: CGRect(x: -1920, y: -990, width: 1920, height: 960),
            taskbarTop: -1020
        )
        let frame = CGRect(x: -1200, y: -1025, width: 400, height: 500)
        XCTAssertEqual(
            lower.liftTargetFrame(for: frame, modes: onlyGeneral),
            CGRect(x: -1200, y: -990, width: 400, height: 465)
        )
    }

    func testGeneralWindowRequiresHorizontalOverlapWithVisibleTaskbar() {
        var narrowBar = tileGeometry
        narrowBar.taskbarHorizontalRange = 800...1100
        let left = CGRect(x: 300, y: 20, width: 300, height: 300)
        XCTAssertNil(narrowBar.liftTargetFrame(for: left, modes: onlyGeneral))
        XCTAssertNil(narrowBar.liftTargetFrame(for: left.offsetBy(dx: 200, dy: 0), modes: onlyGeneral))
        XCTAssertNotNil(narrowBar.liftTargetFrame(for: left.offsetBy(dx: 200.5, dy: 0), modes: onlyGeneral))
        XCTAssertNil(narrowBar.liftTargetFrame(for: left.offsetBy(dx: 800, dy: 0), modes: onlyGeneral))
        XCTAssertEqual(narrowBar.liftKind(for: tileGeometry.visibleFrame, modes: maximizedAndTiles), .maximized)
        XCTAssertEqual(narrowBar.liftKind(for: leftHalf, modes: maximizedAndTiles), .tile)
    }

    func testGeneralWindowSuppressionReleasesOnlyForANewUserOverlap() {
        let native = CGRect(x: 300, y: 20, width: 600, height: 700)
        func releases(_ frame: CGRect, userEra: Bool) -> Bool {
            geometry.suppressionReleasesOnNewFrame(
                frame,
                suppressedNative: native,
                suppressedKind: .general,
                userEra: userEra,
                modes: onlyGeneral
            )
        }
        let moved = native.offsetBy(dx: 90, dy: 10)
        XCTAssertTrue(releases(moved, userEra: true))
        XCTAssertFalse(releases(moved, userEra: false))
        XCTAssertFalse(releases(native.offsetBy(dx: 0, dy: 100), userEra: true))
    }

    func testGeneralWindowCandidateCanBeNarrowAndRemainsTrackedAfterResizing() {
        let context = WindowLiftAvoidanceContext(
            geometry: tileGeometry,
            screenCGFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleCGFrame: CGRect(x: 0, y: 30, width: 1920, height: 1050),
            primaryScreenHeight: 1080
        )
        func isCandidate(_ frame: CGRect, tracked: Bool = false) -> Bool {
            WindowLiftAvoidance.isLiftCandidate(
                quartzFrame: WindowLiftAvoidance.quartzFrame(fromAppKit: frame, primaryScreenHeight: 1080),
                isTracked: tracked,
                context: context,
                modes: onlyGeneral
            )
        }
        let native = CGRect(x: 300, y: 20, width: 300, height: 300)
        let lifted = CGRect(x: 300, y: 74, width: 300, height: 246)
        XCTAssertTrue(isCandidate(native))
        XCTAssertFalse(isCandidate(lifted))
        XCTAssertTrue(isCandidate(lifted, tracked: true))
        XCTAssertFalse(isCandidate(tileGeometry.visibleFrame))
        XCTAssertFalse(isCandidate(leftHalf))
    }

    func testExternalFrameIsUserEraOnlyAfterTheReassertWindow() {
        let lifted = WindowLiftAvoidance.SessionState.lifted(
            WindowLiftAvoidance.LiftedSession(
                generation: 1,
                nativeFrame: leftHalf,
                adjustedFrame: CGRect(x: 0, y: 74, width: 960, height: 976),
                reliftCount: 0,
                settledAt: 100,
                standoffRounds: 0
            )
        )
        XCTAssertFalse(WindowLiftAvoidance.externalFrameIsUserEra(state: lifted, at: 100.2))
        XCTAssertFalse(
            WindowLiftAvoidance.externalFrameIsUserEra(
                state: lifted,
                at: 100 + WindowLiftAvoidance.appReassertWindow
            )
        )
        XCTAssertTrue(
            WindowLiftAvoidance.externalFrameIsUserEra(
                state: lifted,
                at: 100 + WindowLiftAvoidance.appReassertWindow + 0.01
            )
        )

        let abandoned = WindowLiftAvoidance.SessionState.abandoned(
            WindowLiftAvoidance.AbandonedSession(
                generation: 1,
                nativeFrame: leftHalf,
                adjustedFrame: CGRect(x: 0, y: 74, width: 960, height: 976),
                reliftCount: 1,
                reason: .reliftLimitReached,
                abandonedAt: 100,
                standoffRounds: 2
            )
        )
        XCTAssertFalse(WindowLiftAvoidance.externalFrameIsUserEra(state: abandoned, at: 100.5))
        XCTAssertTrue(WindowLiftAvoidance.externalFrameIsUserEra(state: abandoned, at: 102))

        let writing = WindowLiftAvoidance.SessionState.writing(
            WindowLiftAvoidance.WriteAttempt(
                generation: 1,
                latestObservationGeneration: 1,
                nativeFrame: leftHalf,
                targetFrame: CGRect(x: 0, y: 74, width: 960, height: 976),
                reliftCount: 0,
                standoffRounds: 0
            )
        )
        XCTAssertFalse(WindowLiftAvoidance.externalFrameIsUserEra(state: writing, at: 500))
        XCTAssertFalse(WindowLiftAvoidance.externalFrameIsUserEra(state: .idle, at: 500))
    }

    func testUserFrameMemoryConfirmsOnlyAFrameThatSatStill() {
        let small = CGRect(x: 300, y: 200, width: 800, height: 600)
        let grown = CGRect(x: 300, y: 200, width: 900, height: 700)
        var memory = WindowLiftAvoidance.UserFrameMemory(frame: small, at: 10)
        XCTAssertNil(memory.confirmed)
        memory.observe(small, at: 10.2)
        XCTAssertNil(memory.confirmed, "0.2s is not still enough")
        memory.observe(small, at: 10 + WindowLiftAvoidance.userFrameConfirmationInterval)
        XCTAssertEqual(memory.confirmed, small)

        // 확대 애니메이션 중 새 후보만 재시작하고 확정 프레임 유지.
        memory.observe(grown, at: 11)
        XCTAssertEqual(memory.confirmed, small)
        memory.observe(grown, at: 11.1)
        XCTAssertEqual(memory.confirmed, small)
        memory.observe(grown, at: 11 + WindowLiftAvoidance.userFrameConfirmationInterval)
        XCTAssertEqual(memory.confirmed, grown)

        // 요청한 복원 프레임을 기준으로 1pt 착지 오차 허용.
        var seeded = WindowLiftAvoidance.UserFrameMemory(confirmed: small, at: 20)
        XCTAssertEqual(seeded.confirmed, small)
        let landed = CGRect(x: 300, y: 200, width: 801, height: 600)
        seeded.observe(landed, at: 21)
        seeded.observe(landed, at: 22)
        XCTAssertEqual(seeded.confirmed, small, "an in-tolerance landing must not move the target")
        // 서버가 이전 애니메이션 프레임과 착지 프레임을 늦게 보고해도 복원 목표 유지.
        var late = WindowLiftAvoidance.UserFrameMemory(confirmed: small, at: 30)
        late.observe(CGRect(x: 291, y: 192, width: 832, height: 613), at: 30.01)
        late.observe(landed, at: 30.7)
        late.observe(landed, at: 31.5)
        XCTAssertEqual(late.confirmed, small)
        XCTAssertEqual(late.candidate, small)
        let dragged = CGRect(x: 400, y: 200, width: 801, height: 600)
        seeded.observe(dragged, at: 23)
        seeded.observe(dragged, at: 24)
        XCTAssertEqual(seeded.confirmed, dragged)
    }

    func testClickCounterSamplerPairsTwoDownsIntoOneDoubleClick() {
        var sampler = WindowLiftAvoidance.ClickCounterSampler()
        let a = CGPoint(x: 100, y: 900)
        let b = CGPoint(x: 101, y: 901)
        XCTAssertNil(
            sampler.sample(count: 40, location: a, at: 1, doubleClickInterval: 0.55),
            "first sample only sets the baseline"
        )
        XCTAssertNil(sampler.sample(count: 40, location: a, at: 1.05, doubleClickInterval: 0.55))
        XCTAssertNil(
            sampler.sample(count: 41, location: a, at: 1.1, doubleClickInterval: 0.55),
            "one click is not a double-click"
        )
        XCTAssertEqual(
            sampler.sample(count: 42, location: b, at: 1.3, doubleClickInterval: 0.55),
            WindowLiftAvoidance.DoubleClick(location: b, at: 1.3)
        )
        XCTAssertNil(
            sampler.sample(count: 43, location: a, at: 1.4, doubleClickInterval: 0.55),
            "the pair was consumed; a third click starts over"
        )

        // 한 번의 표본 수집 사이에 두 번 누른 입력도 한 쌍으로 처리.
        XCTAssertEqual(
            sampler.sample(count: 45, location: b, at: 3, doubleClickInterval: 0.55),
            WindowLiftAvoidance.DoubleClick(location: b, at: 3)
        )

        // 더블 클릭 간격을 초과한 두 입력은 묶지 않음.
        XCTAssertNil(sampler.sample(count: 46, location: a, at: 5, doubleClickInterval: 0.55))
        XCTAssertNil(sampler.sample(count: 47, location: a, at: 5.6, doubleClickInterval: 0.55))

        // 초기화 후 기준값을 새로 잡아 관찰 중단 중의 클릭 누적 방지.
        sampler.reset()
        XCTAssertNil(sampler.sample(count: 90, location: a, at: 9, doubleClickInterval: 0.55))
    }

    func testUserZoomToggleNeedsARecentTitleRegionDoubleClickAfterTheSettle() {
        let lifted = CGRect(x: 0, y: 56, width: 1920, height: 994)
        let titleBar = CGPoint(x: 900, y: 1040)
        let settledAt: TimeInterval = 100
        func toggle(_ location: CGPoint, clickAt: TimeInterval, now: TimeInterval) -> Bool {
            WindowLiftAvoidance.isUserZoomToggle(
                WindowLiftAvoidance.DoubleClick(location: location, at: clickAt),
                liftedFrame: lifted,
                settledAt: settledAt,
                at: now
            )
        }
        XCTAssertTrue(toggle(titleBar, clickAt: 105, now: 105.4))
        XCTAssertTrue(
            toggle(
                CGPoint(x: 900, y: lifted.maxY - WindowLiftAvoidance.zoomToggleRegionHeight),
                clickAt: 105,
                now: 105.4
            )
        )
        XCTAssertFalse(
            toggle(titleBar, clickAt: 99.9, now: 100.3),
            "the click that maximized the window is not its own undo"
        )
        XCTAssertFalse(
            toggle(titleBar, clickAt: 105, now: 105 + WindowLiftAvoidance.zoomToggleClickWindow + 0.01),
            "too old"
        )
        XCTAssertFalse(toggle(CGPoint(x: 900, y: 500), clickAt: 105, now: 105.4), "content area, not the title region")
        XCTAssertFalse(toggle(CGPoint(x: 900, y: 1060), clickAt: 105, now: 105.4), "menu bar, outside the window")
        XCTAssertFalse(WindowLiftAvoidance.isUserZoomToggle(nil, liftedFrame: lifted, settledAt: settledAt, at: 105))
    }

    func testUserRestoreFrameMovesAllFourEdgesWithIntegralValues() {
        let maximized = CGRect(x: 0, y: 30, width: 1920, height: 1020)
        let small = CGRect(x: 301, y: 203, width: 803, height: 601)
        XCTAssertEqual(WindowLiftAvoidance.userRestoreFrame(from: maximized, to: small, progress: 0), maximized)
        XCTAssertEqual(WindowLiftAvoidance.userRestoreFrame(from: maximized, to: small, progress: 1), small)
        let mid = WindowLiftAvoidance.userRestoreFrame(from: maximized, to: small, progress: 0.37)
        for value in [mid.minX, mid.minY, mid.width, mid.height] {
            XCTAssertEqual(value, value.rounded())
        }
        XCTAssertGreaterThan(mid.minX, maximized.minX)
        XCTAssertLessThan(mid.minX, small.minX)
        XCTAssertLessThan(mid.width, maximized.width)
        XCTAssertGreaterThan(mid.width, small.width)
        XCTAssertLessThan(
            WindowLiftAvoidance.userRestoreAnimationDuration,
            WindowLiftAvoidance.animationDuration
        )
    }

    func testInstantRestoreRetriesAnUnavailableWriteAndOnlyConfirmsTheReadBackTarget() async {
        let native = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let lifted = CGRect(x: 0, y: 30, width: 1920, height: 1000)
        let key = WindowLiftAvoidance.WindowKey(pid: 10, cgWindowID: 1)
        var progress = WindowLiftAvoidance.FrameRestoreProgress(from: lifted, to: native)
        var attempts = 0
        await WindowLiftAvoidance.drainRestorations(for: [key]) {
            false
        } restore: { _ in
            let outcome = await progress.restore(animated: false) { frame, expected in
                XCTAssertEqual(frame, native)
                XCTAssertEqual(expected, lifted)
                attempts += 1
                return attempts == 1 ? .notWritten(current: nil) : .applied(frame)
            }
            XCTAssertEqual(outcome, attempts == 1 ? .unreachable : .restored)
            return [key: outcome]
        }
        XCTAssertEqual(attempts, 2)
        XCTAssertTrue(progress.reachedTarget)
    }

    func testRestoreCanResumeAfterOnlyTheRequestedSizeWasApplied() async {
        let start = CGRect(x: 0, y: 30, width: 960, height: 1000)
        let target = CGRect(x: 200, y: 200, width: 780, height: 600)
        let partial = CGRect(origin: start.origin, size: target.size)
        var progress = WindowLiftAvoidance.FrameRestoreProgress(from: start, to: target)
        let unavailable = await progress.restore(animated: false) { _, _ in .unverified(current: nil) }
        XCTAssertEqual(unavailable, .unreachable)
        XCTAssertFalse(progress.observe(partial.offsetBy(dx: 12, dy: 0)))
        XCTAssertTrue(progress.observe(partial))
        let restored = await progress.restore(animated: false) { frame, expected in
            XCTAssertEqual(expected, partial)
            return .applied(frame)
        }
        XCTAssertEqual(restored, .restored)
    }

    func testAnimatedRestorePreservesAnExternalMoveEvenBetweenStartAndEnd() async {
        let start = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let target = CGRect(x: 300, y: 200, width: 800, height: 600)
        var progress = WindowLiftAvoidance.FrameRestoreProgress(from: start, to: target)
        var writes = 0
        let result = await progress.restore(animated: true) { _, _ in
            writes += 1
            return .notWritten(current: CGRect(x: 190, y: 115, width: 1360, height: 825))
        }
        XCTAssertEqual(result, .handled)
        XCTAssertEqual(writes, 1)
        XCTAssertFalse(progress.reachedTarget)
    }

    func testAnimatedRestoreRetainsItsLastConfirmedFrameForTheRetry() async {
        let start = CGRect(x: 0, y: 30, width: 1920, height: 1050)
        let target = CGRect(x: 300, y: 200, width: 800, height: 600)
        var progress = WindowLiftAvoidance.FrameRestoreProgress(from: start, to: target)
        var lastApplied = start
        let interrupted = await progress.restore(animated: true) { frame, expected in
            XCTAssertEqual(expected, lastApplied)
            guard !WindowLiftAvoidance.framesMatch(lastApplied, start) else {
                lastApplied = frame
                return .applied(frame)
            }
            return .notWritten(current: nil)
        }
        XCTAssertEqual(interrupted, .unreachable)
        XCTAssertFalse(progress.observe(lastApplied.offsetBy(dx: 20, dy: 0)))
        XCTAssertTrue(progress.observe(lastApplied))
        let restored = await progress.restore(animated: true) { frame, expected in
            XCTAssertEqual(expected, lastApplied)
            lastApplied = frame
            return .applied(frame)
        }
        XCTAssertEqual(restored, .restored)
        XCTAssertTrue(progress.reachedTarget)
    }

    func testSuppressionReleasesOnANewEligibleFrameOnlyInTheUserEra() {
        let full = tileGeometry.visibleFrame
        func releases(
            _ frame: CGRect,
            native: CGRect,
            suppressedKind: WindowLiftAvoidance.Kind = .tile,
            userEra: Bool = true,
            tiles: Bool = true
        ) -> Bool {
            tileGeometry.suppressionReleasesOnNewFrame(
                frame,
                suppressedNative: native,
                suppressedKind: suppressedKind,
                userEra: userEra,
                modes: .init(maximized: true, tiles: tiles, general: false)
            )
        }

        // 다른 타일·최대화와 타일 간 전환·여백 변경은 새 사용자 배치로 처리.
        XCTAssertTrue(releases(rightHalf, native: leftHalf))
        XCTAssertTrue(releases(full, native: leftHalf))
        XCTAssertTrue(releases(leftHalf, native: full, suppressedKind: .maximized))
        XCTAssertTrue(releases(leftHalfWithMargins, native: leftHalf))

        // 앱이나 창 관리자의 즉각적인 재배치는 원래 프레임 일치 규칙 유지.
        XCTAssertFalse(releases(rightHalf, native: leftHalf, userEra: false))
        XCTAssertFalse(releases(leftHalfWithMargins, native: leftHalf, userEra: false))

        // 최대화 프레임 간 전환은 감지 허용 구간의 반대쪽에 있어도 기존 규칙 유지.
        XCTAssertFalse(
            releases(
                CGRect(x: -12, y: 0, width: 1944, height: 1050),
                native: CGRect(x: 12, y: 0, width: 1896, height: 1050),
                suppressedKind: .maximized
            )
        )

        // 배치 대상이 아니거나 타일 기능이 꺼져 있으면 억제 유지.
        XCTAssertFalse(releases(CGRect(x: 300, y: 200, width: 900, height: 600), native: leftHalf))
        XCTAssertFalse(releases(rightHalf, native: leftHalf, tiles: false))
    }

    func testSuppressionReleasesWhenAMaximizedWindowIsMaximizedOnAnotherScreen() {
        let screenB = WindowLiftAvoidance.Geometry(
            screenFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1920, y: 0, width: 1920, height: 1050),
            taskbarTop: 72
        )
        let nativeOnA = tileGeometry.visibleFrame
        let maximizedOnB = screenB.visibleFrame
        func releases(
            _ frame: CGRect,
            native: CGRect? = nil,
            suppressedKind: WindowLiftAvoidance.Kind = .maximized,
            userEra: Bool,
            modes: WindowLiftAvoidance.Modes
        ) -> Bool {
            screenB.suppressionReleasesOnNewFrame(
                frame,
                suppressedNative: native ?? nativeOnA,
                suppressedKind: suppressedKind,
                userEra: userEra,
                modes: modes
            )
        }

        // A에서 보류한 사유가 사용자 조작으로 분류되지 않았어도 B에서 다시 최대화되면 조정 재개.
        for modes in [onlyMaximized, maximizedAndTiles] {
            for userEra in [false, true] {
                XCTAssertTrue(
                    releases(maximizedOnB, userEra: userEra, modes: modes),
                    "tiles=\(modes.tiles) userEra=\(userEra)"
                )
            }
        }

        // 같은 화면의 재최대화, 이동 중인 일반 크기 창, 분할 창 보류, 최대화 조정 끔은 기존 규칙 유지.
        XCTAssertFalse(releases(maximizedOnB, native: maximizedOnB, userEra: false, modes: maximizedAndTiles))
        XCTAssertFalse(
            releases(CGRect(x: 2300, y: 200, width: 900, height: 600), userEra: true, modes: maximizedAndTiles)
        )
        XCTAssertFalse(releases(maximizedOnB, suppressedKind: .tile, userEra: false, modes: maximizedAndTiles))
        XCTAssertFalse(
            releases(maximizedOnB, userEra: true, modes: .init(maximized: false, tiles: true, general: false))
        )
    }

    func testLiftCandidateGateAddsTilesAndTrackedWindowsToTheWidthGate() {
        let context = WindowLiftAvoidanceContext(
            geometry: tileGeometry,
            screenCGFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleCGFrame: CGRect(x: 0, y: 30, width: 1920, height: 1050),
            primaryScreenHeight: 1080
        )
        func isCandidate(_ quartzFrame: CGRect, tracked: Bool = false, tiles: Bool = true) -> Bool {
            WindowLiftAvoidance.isLiftCandidate(
                quartzFrame: quartzFrame,
                isTracked: tracked,
                context: context,
                modes: .init(maximized: true, tiles: tiles, general: false)
            )
        }
        let wide = CGRect(x: 100, y: 100, width: 1400, height: 700)
        let leftHalfQuartz = CGRect(x: 0, y: 30, width: 960, height: 1050)
        let liftedLeftHalfQuartz = CGRect(x: 0, y: 30, width: 960, height: 976)
        let floating = CGRect(x: 300, y: 200, width: 900, height: 600)

        XCTAssertTrue(isCandidate(wide))
        XCTAssertTrue(isCandidate(leftHalfQuartz))
        XCTAssertFalse(isCandidate(floating))
        // 이미 올린 타일은 너비·하단 배치 조건에서 벗어나도 추적 중인 세션으로 후보 유지.
        XCTAssertFalse(isCandidate(liftedLeftHalfQuartz))
        XCTAssertTrue(isCandidate(liftedLeftHalfQuartz, tracked: true))

        // 타일 기능이 꺼지면 화면 너비 0.7배 조건만 적용.
        XCTAssertTrue(isCandidate(wide, tiles: false))
        XCTAssertFalse(isCandidate(leftHalfQuartz, tiles: false))
        XCTAssertFalse(isCandidate(liftedLeftHalfQuartz, tracked: true, tiles: false))
    }

    // MARK: - 재시도 간격과 창 애니메이션 처리

    func testPollScheduleHasOnlyImmediateHundredAndTwoHundredFiftyMillisecondAttempts() {
        let schedule = WindowLiftAvoidance.PollSchedule.standard

        XCTAssertEqual(schedule.deadlines, [0, 0.1, 0.25])
        let delays = schedule.incrementalDelays
        XCTAssertEqual(delays.count, 3)
        for (actual, expected) in zip(delays, [0, 0.1, 0.15]) {
            XCTAssertEqual(actual, expected, accuracy: 0.0001)
        }
        XCTAssertEqual(schedule.remainingDelay(for: 2, elapsed: 0.2) ?? -1, 0.05, accuracy: 0.0001)
        XCTAssertNil(schedule.remainingDelay(for: 3, elapsed: 0))
    }

    func testGlobalAndTrackedSessionCGCadencesStaySeparate() {
        XCTAssertEqual(WindowLiftAvoidance.globalDetectionInterval, 0.2, accuracy: 0.0001)
        XCTAssertEqual(WindowLiftAvoidance.trackedSessionProbeInterval, 0.05, accuracy: 0.0001)
        XCTAssertLessThan(
            WindowLiftAvoidance.trackedSessionProbeInterval,
            WindowLiftAvoidance.globalDetectionInterval
        )
    }

    func testEaseInOutCubicIsClampedMonotonicAndSymmetric() {
        let samples = stride(from: -0.2, through: 1.2, by: 0.05).map {
            WindowLiftAvoidance.easeInOutCubic($0)
        }

        XCTAssertEqual(samples.first, 0)
        XCTAssertEqual(samples.last, 1)
        for pair in zip(samples, samples.dropFirst()) {
            XCTAssertLessThanOrEqual(pair.0, pair.1)
        }
        XCTAssertEqual(WindowLiftAvoidance.easeInOutCubic(0.5), 0.5, accuracy: 0.0001)
        XCTAssertEqual(
            WindowLiftAvoidance.easeInOutCubic(0.25),
            1 - WindowLiftAvoidance.easeInOutCubic(0.75),
            accuracy: 0.0001
        )
    }

    func testInterpolatedFrameKeepsTopStableForLiftGeometry() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))

        for progress in stride(from: 0.0, through: 1.0, by: 0.1) {
            let sample = WindowLiftAvoidance.interpolatedFrame(
                from: visibleFrame,
                to: target,
                progress: progress
            )
            XCTAssertEqual(sample.maxY, visibleFrame.maxY, accuracy: 0.0001)
            XCTAssertEqual(sample.minX, visibleFrame.minX, accuracy: 0.0001)
            XCTAssertEqual(sample.width, visibleFrame.width, accuracy: 0.0001)
        }
    }

    func testRebasedAnimationProgressUsesRemainingHardDeadline() {
        XCTAssertEqual(
            WindowLiftAvoidance.rebasedAnimationProgress(0.5, startingAt: 0),
            0.5,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            WindowLiftAvoidance.rebasedAnimationProgress(0.4, startingAt: 0.4),
            0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            WindowLiftAvoidance.rebasedAnimationProgress(0.7, startingAt: 0.4),
            0.5,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            WindowLiftAvoidance.rebasedAnimationProgress(1, startingAt: 0.4),
            1,
            accuracy: 0.0001
        )
    }

    func testFrameClassificationUsesTargetNativeTrajectoryExternalPriority() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )

        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(
                of: target,
                nativeFrame: visibleFrame,
                targetFrame: target
            ),
            .target
        )
        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(
                of: visibleFrame,
                nativeFrame: visibleFrame,
                targetFrame: target
            ),
            .native
        )
        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(
                of: midpoint,
                nativeFrame: visibleFrame,
                targetFrame: target
            ),
            .managedTrajectory
        )
        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(
                of: midpoint.offsetBy(dx: 2.1, dy: 0),
                nativeFrame: visibleFrame,
                targetFrame: target
            ),
            .external
        )
        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(
                of: CGRect(
                    x: midpoint.minX,
                    y: target.minY + 2.1,
                    width: midpoint.width,
                    height: midpoint.maxY - target.minY - 2.1
                ),
                nativeFrame: visibleFrame,
                targetFrame: target
            ),
            .external
        )
    }

    func testFrameClassificationPrefersTargetWhenEndpointTolerancesOverlap() {
        let native = CGRect(x: 0, y: 0, width: 100, height: 100)
        let target = CGRect(x: 0, y: 3, width: 100, height: 97)
        let matchesBothEndpoints = CGRect(x: 0, y: 1.5, width: 100, height: 98.5)

        XCTAssertTrue(WindowLiftAvoidance.framesMatch(matchesBothEndpoints, native))
        XCTAssertTrue(WindowLiftAvoidance.framesMatch(matchesBothEndpoints, target))
        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(
                of: matchesBothEndpoints,
                nativeFrame: native,
                targetFrame: target
            ),
            .target
        )
    }

    func testStableSamplesUseVerificationTolerance() {
        XCTAssertTrue(
            WindowLiftAvoidance.samplesAreStable(
                visibleFrame.offsetBy(dx: 2, dy: -2),
                comparedTo: visibleFrame
            )
        )
        XCTAssertFalse(
            WindowLiftAvoidance.samplesAreStable(
                visibleFrame.offsetBy(dx: 2.1, dy: 0),
                comparedTo: visibleFrame
            )
        )
        XCTAssertFalse(
            WindowLiftAvoidance.samplesAreStable(
                CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 100),
                comparedTo: visibleFrame
            )
        )
    }

    func testThreeWayStableSamplesRejectAccumulatedPairwiseDrift() {
        XCTAssertTrue(
            WindowLiftAvoidance.samplesAreStable(
                initialCGFrame: visibleFrame,
                confirmedCGFrame: visibleFrame.offsetBy(dx: 1, dy: 0),
                confirmedAXFrame: visibleFrame.offsetBy(dx: -1, dy: 0)
            )
        )

        XCTAssertFalse(
            WindowLiftAvoidance.samplesAreStable(
                initialCGFrame: visibleFrame,
                confirmedCGFrame: visibleFrame.offsetBy(dx: 2, dy: 0),
                confirmedAXFrame: visibleFrame.offsetBy(dx: 4, dy: 0)
            )
        )
    }

    func testMovedCandidateCanBecomeFreshStableCandidateOnNextScan() {
        let settledFrame = visibleFrame.offsetBy(dx: 0, dy: 5)

        XCTAssertFalse(
            WindowLiftAvoidance.samplesAreStable(
                settledFrame,
                comparedTo: visibleFrame
            )
        )
        XCTAssertTrue(
            WindowLiftAvoidance.samplesAreStable(
                settledFrame,
                comparedTo: settledFrame
            )
        )
    }

    // MARK: - 창 위치 복원과 종료된 창 정리

    func testRollbackOnlyRestoresFrameStillOwnedByOurFailedWrite() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))

        XCTAssertEqual(
            WindowLiftAvoidance.rollbackDecision(
                originalFrame: visibleFrame,
                attemptedFrame: target,
                currentFrame: target
            ),
            .restore(visibleFrame)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.rollbackDecision(
                originalFrame: visibleFrame,
                attemptedFrame: target,
                currentFrame: visibleFrame
            ),
            .notNeeded
        )
        XCTAssertEqual(
            WindowLiftAvoidance.rollbackDecision(
                originalFrame: visibleFrame,
                attemptedFrame: target,
                currentFrame: CGRect(x: 200, y: 120, width: 900, height: 700)
            ),
            .preserveCurrent
        )
        XCTAssertEqual(
            WindowLiftAvoidance.rollbackDecision(
                originalFrame: visibleFrame,
                attemptedFrame: target,
                currentFrame: nil
            ),
            .preserveCurrent
        )
    }

    func testDeadWindowPruningUsesPidAndWindowIDTogether() {
        let live = WindowLiftAvoidance.WindowKey(pid: 100, cgWindowID: 7)
        let dead = WindowLiftAvoidance.WindowKey(pid: 100, cgWindowID: 8)
        let reusedByOtherProcess = WindowLiftAvoidance.WindowKey(pid: 200, cgWindowID: 8)
        let states = [live: "live", dead: "dead"]

        XCTAssertEqual(
            WindowLiftAvoidance.deadWindowKeys(
                tracked: Set(states.keys),
                live: [live, reusedByOtherProcess]
            ),
            [dead]
        )
        XCTAssertEqual(
            WindowLiftAvoidance.prunedStates(
                states,
                liveWindowKeys: [live, reusedByOtherProcess]
            ),
            [live: "live"]
        )
    }

    func testDeadWindowPruningIgnoresWindowsTrackedAfterLiveQueryStarted() {
        let checked = WindowLiftAvoidance.WindowKey(pid: 100, cgWindowID: 7)
        let trackedAfterQuery = WindowLiftAvoidance.WindowKey(pid: 100, cgWindowID: 8)

        // 생존 조회는 시작 시점의 관리 창만 확인하므로 이후 추가된 창은 다음 조회까지 유지.
        XCTAssertEqual(
            WindowLiftAvoidance.prunableDeadWindowKeys(
                tracked: [checked, trackedAfterQuery],
                checked: [checked],
                live: [],
                observationGeneration: 6,
                observationWatermarks: [:]
            ),
            [checked]
        )
    }

    func testOlderGlobalDeadSnapshotCannotOverrideNewerTrackedObservation() {
        let tracked = WindowLiftAvoidance.WindowKey(pid: 100, cgWindowID: 7)
        let watermarks: [WindowLiftAvoidance.WindowKey: UInt64] = [tracked: 5]

        XCTAssertEqual(
            WindowLiftAvoidance.prunableDeadWindowKeys(
                tracked: [tracked],
                checked: [tracked],
                live: [],
                observationGeneration: 4,
                observationWatermarks: watermarks
            ),
            []
        )
        XCTAssertEqual(
            WindowLiftAvoidance.prunableDeadWindowKeys(
                tracked: [tracked],
                checked: [tracked],
                live: [],
                observationGeneration: 6,
                observationWatermarks: watermarks
            ),
            [tracked]
        )
    }

    func testPollCadenceUsesSlowIdleAndPreservesFastTrackedIntervals() {
        XCTAssertEqual(
            WindowLiftAvoidance.PollCadence.interval(
                hasSessions: false,
                hasSuppressedFrames: false,
                isRestoring: false
            ),
            1.0,
            accuracy: 0.0001
        )

        for input in [(true, false, false), (false, true, false), (false, false, true)] {
            XCTAssertEqual(
                WindowLiftAvoidance.PollCadence.interval(
                    hasSessions: input.0,
                    hasSuppressedFrames: input.1,
                    isRestoring: input.2
                ),
                WindowLiftAvoidance.globalDetectionInterval,
                accuracy: 0.0001
            )
        }
    }

    func testEventPollCoalescerStartsLeadingAndOneTrailingPoll() {
        var coalescer = WindowLiftAvoidance.EventPollCoalescer()

        XCTAssertEqual(coalescer.request(at: 10, scanInFlight: false), .start)
        XCTAssertEqual(coalescer.request(at: 10.05, scanInFlight: true), .none)
        XCTAssertTrue(coalescer.pending)

        guard case let .schedule(delay) = coalescer.scanCompleted(at: 10.08) else {
            return XCTFail("an event during the active scan must schedule a trailing poll")
        }
        XCTAssertEqual(delay, 0.12, accuracy: 0.0001)
        XCTAssertEqual(coalescer.cooldownFired(at: 10.2, scanInFlight: false), .start)
        XCTAssertFalse(coalescer.pending)
    }

    func testEventPollCoalescerRetainsEventWhilePeriodicScanIsInFlight() {
        var coalescer = WindowLiftAvoidance.EventPollCoalescer()

        XCTAssertEqual(coalescer.request(at: 20, scanInFlight: true), .none)
        XCTAssertTrue(coalescer.pending)
        XCTAssertEqual(coalescer.scanCompleted(at: 20.05), .start)
        XCTAssertFalse(coalescer.pending)
    }

    func testEventPollCoalescerCollapsesCooldownBurstAndResetClearsIt() {
        var coalescer = WindowLiftAvoidance.EventPollCoalescer()

        XCTAssertEqual(coalescer.request(at: 30, scanInFlight: false), .start)
        guard case let .schedule(firstDelay) = coalescer.request(at: 30.04, scanInFlight: false) else {
            return XCTFail("cooldown event must schedule a trailing poll")
        }
        XCTAssertEqual(firstDelay, 0.16, accuracy: 0.0001)
        guard case let .schedule(secondDelay) = coalescer.request(at: 30.1, scanInFlight: false) else {
            return XCTFail("burst must remain coalesced behind the same cooldown")
        }
        XCTAssertEqual(secondDelay, 0.1, accuracy: 0.0001)

        coalescer.reset()
        XCTAssertFalse(coalescer.pending)
        XCTAssertNil(coalescer.lastStartedAt)
        XCTAssertEqual(coalescer.cooldownFired(at: 30.2, scanInFlight: false), .none)
    }

    // MARK: - 창을 담당할 디스플레이 선택

    func testOwningContextIndexPrefersMajorityThenLargestOverlap() {
        let left = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let right = CGRect(x: 1512, y: 0, width: 1920, height: 1080)
        XCTAssertEqual(
            WindowLiftAvoidance.owningContextIndex(
                for: CGRect(x: 100, y: 100, width: 1200, height: 800),
                screenCGFrames: [left, right]
            ),
            0
        )
        XCTAssertEqual(
            WindowLiftAvoidance.owningContextIndex(
                for: CGRect(x: 1600, y: 0, width: 1800, height: 1000),
                screenCGFrames: [left, right]
            ),
            1
        )
        // 두 화면 모두 창 면적의 절반 미만이면 겹치는 면적이 큰 화면 선택.
        XCTAssertEqual(
            WindowLiftAvoidance.owningContextIndex(
                for: CGRect(x: 1000, y: 500, width: 1200, height: 900),
                screenCGFrames: [left, right]
            ),
            1
        )
        XCTAssertNil(
            WindowLiftAvoidance.owningContextIndex(
                for: CGRect(x: 5000, y: 0, width: 100, height: 100),
                screenCGFrames: [left, right]
            )
        )
        XCTAssertNil(WindowLiftAvoidance.owningContextIndex(for: .zero, screenCGFrames: [left]))
    }
}

extension WindowLiftAvoidanceTests {
    func testGeneralWindowKeepsAppliedFrameAfterDragWithoutGeometryChange() {
        let target = CGRect(x: 145, y: 62, width: 500, height: 330)
        XCTAssertEqual(
            WindowLiftAvoidance.generalWindowObservation(at: target, target: target, userDraggedWindow: true),
            .keep
        )
        XCTAssertTrue(
            WindowLiftAvoidance.generalWindowCanRestore(current: target.offsetBy(dx: 0.5, dy: 0), applied: target)
        )
        XCTAssertFalse(
            WindowLiftAvoidance.generalWindowCanRestore(current: target.offsetBy(dx: 1, dy: 0), applied: target)
        )
    }

    func testRestorationDrainWaitsForMouseReleaseAndRechecksOnlyDeferredWindows() async {
        let handled = WindowLiftAvoidance.WindowKey(pid: 10, cgWindowID: 1)
        let dragged = WindowLiftAvoidance.WindowKey(pid: 10, cgWindowID: 2)
        var passes: [Set<WindowLiftAvoidance.WindowKey>] = []
        var mouseChecks = 0

        await WindowLiftAvoidance.drainRestorations(for: [handled, dragged]) {
            mouseChecks += 1
            return mouseChecks == 1
        } restore: { keys in
            passes.append(keys)
            if passes.count == 1 { return [dragged: .waitingForMouseRelease] }
            XCTAssertEqual(mouseChecks, 2)
            return [:]
        }

        XCTAssertEqual(passes, [[handled, dragged], [dragged]])
    }

    func testRestorationDrainRetriesUnavailableWindowsWithBoundedBackoff() async {
        let recovered = WindowLiftAvoidance.WindowKey(pid: 10, cgWindowID: 1)
        let unavailable = WindowLiftAvoidance.WindowKey(pid: 10, cgWindowID: 2)
        var attempts = 0
        await WindowLiftAvoidance.drainRestorations(for: [recovered, unavailable]) {
            XCTFail("AX failure alone should not wait for a mouse gesture")
            return false
        } restore: { keys in
            attempts += 1
            XCTAssertEqual(keys, attempts <= 3 ? [recovered, unavailable] : [unavailable])
            return attempts < 3 ? [recovered: .unreachable, unavailable: .unreachable] : [unavailable: .unreachable]
        }
        XCTAssertEqual(attempts, 4)
    }

    func testCancellingRestorationWhileMouseIsDownStopsWithoutAnotherWrite() async {
        let key = WindowLiftAvoidance.WindowKey(pid: 10, cgWindowID: 1)
        let deferred = expectation(description: "restore deferred for drag")
        let drain = Task {
            var attempts = 0
            await WindowLiftAvoidance.drainRestorations(for: [key], mouseIsDown: { true }) { _ in
                attempts += 1
                deferred.fulfill()
                return [key: .waitingForMouseRelease]
            }
            return attempts
        }
        await fulfillment(of: [deferred], timeout: 2)
        drain.cancel()
        let attempts = await drain.value
        XCTAssertEqual(attempts, 1)
    }

    func testGeneralWindowRelinquishesManualResizeOnManagedTrajectory() {
        let native = CGRect(x: 145, y: 36, width: 500, height: 356)
        let target = CGRect(x: 145, y: 62, width: 500, height: 330)
        let resized = CGRect(x: 145, y: 50, width: 500, height: 342)
        XCTAssertEqual(
            WindowLiftAvoidance.frameClassification(of: resized, nativeFrame: native, targetFrame: target),
            .managedTrajectory
        )
        XCTAssertEqual(
            WindowLiftAvoidance.generalWindowObservation(at: resized, target: target, userDraggedWindow: true),
            .relinquish
        )
        XCTAssertFalse(WindowLiftAvoidance.generalWindowCanRestore(current: resized, applied: target))
    }

    func testGeneralWindowSuppressesExternalReassertionOfNativeOrIntermediateFrame() {
        let target = CGRect(x: 145, y: 62, width: 500, height: 330)
        for bottom in [36, 50] {
            let reasserted = CGRect(x: 145, y: bottom, width: 500, height: 392 - bottom)
            XCTAssertEqual(
                WindowLiftAvoidance.generalWindowObservation(at: reasserted, target: target, userDraggedWindow: false),
                .suppress
            )
            XCTAssertFalse(WindowLiftAvoidance.generalWindowCanRestore(current: reasserted, applied: target))
        }
    }
}
