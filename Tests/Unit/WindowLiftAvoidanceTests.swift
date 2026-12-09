import CoreGraphics
import XCTest

final class WindowLiftAvoidanceTests: XCTestCase {
    private let onlyMaximized = WindowLiftAvoidance.Modes(maximized: true, tiles: false, general: false)
    private let maximizedAndTiles = WindowLiftAvoidance.Modes(maximized: true, tiles: true, general: false)
    private let onlyGeneral = WindowLiftAvoidance.Modes(maximized: false, tiles: false, general: true)
    private let visibleFrame = CGRect(x: 0, y: 0, width: 1512, height: 949)
    private let geometry = WindowLiftAvoidance.Geometry(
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
        func releases(_ frame: CGRect, native: CGRect, userEra: Bool = true, tiles: Bool = true) -> Bool {
            tileGeometry.suppressionReleasesOnNewFrame(
                frame,
                suppressedNative: native,
                userEra: userEra,
                modes: .init(maximized: true, tiles: tiles, general: false)
            )
        }

        // 다른 타일·최대화와 타일 간 전환·여백 변경은 새 사용자 배치로 처리.
        XCTAssertTrue(releases(rightHalf, native: leftHalf))
        XCTAssertTrue(releases(full, native: leftHalf))
        XCTAssertTrue(releases(leftHalf, native: full))
        XCTAssertTrue(releases(leftHalfWithMargins, native: leftHalf))

        // 앱이나 창 관리자의 즉각적인 재배치는 원래 프레임 일치 규칙 유지.
        XCTAssertFalse(releases(rightHalf, native: leftHalf, userEra: false))
        XCTAssertFalse(releases(leftHalfWithMargins, native: leftHalf, userEra: false))

        // 최대화 프레임 간 전환은 감지 허용 구간의 반대쪽에 있어도 기존 규칙 유지.
        XCTAssertFalse(
            releases(
                CGRect(x: -12, y: 0, width: 1944, height: 1050),
                native: CGRect(x: 12, y: 0, width: 1896, height: 1050)
            )
        )

        // 배치 대상이 아니거나 타일 기능이 꺼져 있으면 억제 유지.
        XCTAssertFalse(releases(CGRect(x: 300, y: 200, width: 900, height: 600), native: leftHalf))
        XCTAssertFalse(releases(rightHalf, native: leftHalf, tiles: false))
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

    // MARK: - 창 위치 보정 세션의 상태 전환

    func testInitialDetectionWritesThenRecordsLift() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        var transition = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )

        XCTAssertEqual(
            transition.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 1, isRelift: false)
        )
        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .writeFinished(generation: 1, at: 1000.6, actualFrame: target, reliftCount: 0)
        )

        guard case let .lifted(session) = transition.state else {
            return XCTFail("Expected lifted state")
        }
        XCTAssertEqual(session.reliftCount, 0)
        XCTAssertEqual(session.adjustedFrame, target)
        XCTAssertEqual(session.settledAt, 1000.6)
        XCTAssertEqual(session.standoffRounds, 0)
    }

    func testOneReliftIsAllowedThenThirdMaximizeDetectionAbandons() throws {
        // 각 최대화 재감지가 직전 쓰기 완료 후 1초 안에 들어와 앱의 재배치로 처리.
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        var transition = completedLift(generation: 1, target: target)

        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .maximizedDetected(
                generation: 2,
                at: 1000.9,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            transition.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: true)
        )
        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .writeFinished(generation: 2, at: 1001.2, actualFrame: target, reliftCount: 1)
        )

        transition = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .maximizedDetected(
                generation: 3,
                at: 1001.6,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(transition.action, .abandon(.reliftLimitReached))
        guard case let .abandoned(session) = transition.state else {
            return XCTFail("Expected abandoned state")
        }
        XCTAssertEqual(session.reliftCount, 1)
        XCTAssertEqual(session.abandonedAt, 1001.6)

        let repeated = WindowLiftAvoidance.reduce(
            state: transition.state,
            event: .maximizedDetected(
                generation: 4,
                at: 1002.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(repeated.action, .none)
        guard case let .abandoned(repeatedSession) = repeated.state else {
            return XCTFail("Abandoned session must persist while the window remains maximized")
        }
        XCTAssertEqual(repeatedSession.abandonedAt, 1001.6, "이후 관찰에서는 abandonedAt을 유지해야 합니다.")
    }

    func testLeavingMaximizedClearsLiftedAndAbandonedSessions() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 180, y: 140, width: 1000, height: 700)
        let lifted = completedLift(generation: 1, target: target).state

        let clearedLifted = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(generation: 2, at: 1000.8, frame: manualFrame)
        )
        XCTAssertEqual(clearedLifted, .init(state: .idle, action: .clear))

        let abandoned = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .maximizedDetected(
                generation: 2,
                at: 1000.9,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        let failed = WindowLiftAvoidance.reduce(
            state: abandoned.state,
            event: .writeFailed(generation: 2, at: 1001.0, reliftCount: 1)
        )
        guard case .abandoned = failed.state else { return XCTFail("Expected failed write to abandon") }

        let clearedAbandoned = WindowLiftAvoidance.reduce(
            state: failed.state,
            event: .nonMaximizedObserved(generation: 3, at: 1001.2, frame: manualFrame)
        )
        XCTAssertEqual(clearedAbandoned, .init(state: .idle, action: .clear))
    }

    func testObservingOurAdjustedFrameDoesNotClearSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = completedLift(generation: 1, target: target).state

        let transition = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(
                generation: 2,
                at: 1000.8,
                frame: target.offsetBy(dx: 1, dy: -1)
            )
        )

        XCTAssertEqual(transition.action, .none)
        guard case let .lifted(session) = transition.state else {
            return XCTFail("Expected lifted session to remain active")
        }
        XCTAssertEqual(session.generation, 2)
        XCTAssertEqual(session.settledAt, 1000.6, "목표 프레임을 관찰하면 generation만 갱신하고 settledAt은 유지해야 합니다.")
    }

    func testStaleWriteCompletionAndObservationCannotChangeNewerSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 10,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state

        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: writing,
                event: .writeFinished(generation: 9, at: 1000.3, actualFrame: target, reliftCount: 0)
            ),
            .init(state: writing, action: .none)
        )

        let lifted = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFinished(generation: 10, at: 1000.6, actualFrame: target, reliftCount: 0)
        ).state
        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: lifted,
                event: .nonMaximizedObserved(
                    generation: 9,
                    at: 1000.7,
                    frame: CGRect(x: 10, y: 10, width: 500, height: 500)
                )
            ),
            .init(state: lifted, action: .none)
        )
    }

    func testWritingManagedTrajectoryContinuesButExternalFrameClearsAndLateCompletionIsIgnored() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )

        let managed = WindowLiftAvoidance.reduce(
            state: writing,
            event: .nonMaximizedObserved(generation: 2, at: 1000.2, frame: midpoint)
        )
        XCTAssertEqual(managed.action, .none)
        guard case let .writing(managedAttempt) = managed.state else {
            return XCTFail("Expected the managed trajectory to keep the write active")
        }
        XCTAssertEqual(managedAttempt.generation, 1)
        XCTAssertEqual(managedAttempt.latestObservationGeneration, 2)

        let manualFrame = CGRect(x: 140, y: 120, width: 900, height: 700)
        let cleared = WindowLiftAvoidance.reduce(
            state: managed.state,
            event: .nonMaximizedObserved(generation: 3, at: 1000.3, frame: manualFrame)
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))

        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: cleared.state,
                event: .writeFinished(generation: 1, at: 1000.6, actualFrame: target, reliftCount: 0)
            ),
            .init(state: .idle, action: .none)
        )

        let restarted = WindowLiftAvoidance.reduce(
            state: cleared.state,
            event: .maximizedDetected(
                generation: 4,
                at: 1001.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            restarted.action,
            .write(
                targetFrame: target,
                rollbackFrame: visibleFrame,
                generation: 4,
                isRelift: false
            )
        )
        guard case let .writing(restartedAttempt) = restarted.state else {
            return XCTFail("Expected a fresh writing session")
        }
        XCTAssertEqual(restartedAttempt.reliftCount, 0)
    }

    func testWritingIgnoresOlderFrameFromTheOtherCGProbeCadence() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )
        let manualFrame = CGRect(x: 140, y: 120, width: 900, height: 700)
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let newerManagedObservation = WindowLiftAvoidance.reduce(
            state: writing,
            event: .nonMaximizedObserved(generation: 3, at: 1000.2, frame: midpoint)
        )

        let lateExternalObservation = WindowLiftAvoidance.reduce(
            state: newerManagedObservation.state,
            event: .nonMaximizedObserved(generation: 2, at: 1000.25, frame: manualFrame)
        )
        XCTAssertEqual(
            lateExternalObservation,
            .init(
                state: newerManagedObservation.state,
                action: .none
            )
        )

        let completed = WindowLiftAvoidance.reduce(
            state: newerManagedObservation.state,
            event: .writeFinished(generation: 1, at: 1000.6, actualFrame: target, reliftCount: 0)
        )
        guard case let .lifted(session) = completed.state else {
            return XCTFail("Expected the original serial writer to complete")
        }
        XCTAssertEqual(session.generation, 3)
        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: completed.state,
                event: .nonMaximizedObserved(generation: 2, at: 1000.7, frame: manualFrame)
            ),
            .init(state: completed.state, action: .none)
        )

        XCTAssertEqual(
            WindowLiftAvoidance.reduce(
                state: completed.state,
                event: .nonMaximizedObserved(generation: 4, at: 1000.8, frame: manualFrame)
            ),
            .init(state: .idle, action: .clear)
        )
    }

    func testWriterCanReportOneInternalReliftAndSecondSnapSeparately() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 10,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state

        let completed = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFinished(generation: 10, at: 1000.6, actualFrame: target, reliftCount: 1)
        )
        guard case let .lifted(lifted) = completed.state else {
            return XCTFail("Expected internally relifted write to complete")
        }
        XCTAssertEqual(lifted.reliftCount, 1)

        let secondWriting = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 20,
                at: 1002,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let abandoned = WindowLiftAvoidance.reduce(
            state: secondWriting,
            event: .reliftLimitReached(generation: 20, at: 1002.5, reliftCount: 1)
        )
        XCTAssertEqual(abandoned.action, .abandon(.reliftLimitReached))
        guard case let .abandoned(session) = abandoned.state else {
            return XCTFail("Expected second native snap to abandon")
        }
        XCTAssertEqual(session.reliftCount, 1)
        XCTAssertEqual(session.reason, .reliftLimitReached)
        XCTAssertEqual(session.abandonedAt, 1002.5)
    }

    func testTrueWriteFailureHasDedicatedEvent() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 4,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state

        let failed = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFailed(generation: 4, at: 1000.4, reliftCount: 0)
        )
        XCTAssertEqual(failed.action, .abandon(.writeFailed))
        guard case let .abandoned(session) = failed.state else {
            return XCTFail("Expected true AX failure to abandon")
        }
        XCTAssertEqual(session.reason, .writeFailed)
        XCTAssertEqual(session.reliftCount, 0)
    }

    func testWriteFinishedEnforcesFinalTwoPointVerificationTolerance() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let withinTolerance = CGRect(
            x: target.minX,
            y: target.minY - 2,
            width: target.width,
            height: target.height + 2
        )
        let acceptedWriting = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let accepted = WindowLiftAvoidance.reduce(
            state: acceptedWriting,
            event: .writeFinished(generation: 1, at: 1000.6, actualFrame: withinTolerance, reliftCount: 0)
        )
        guard case .lifted = accepted.state else {
            return XCTFail("Expected a final frame at the 2pt boundary to be accepted")
        }

        let outsideTolerance = CGRect(
            x: target.minX,
            y: target.minY - 2.1,
            width: target.width,
            height: target.height + 2.1
        )
        let rejectedWriting = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 2,
                at: 1002,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let rejected = WindowLiftAvoidance.reduce(
            state: rejectedWriting,
            event: .writeFinished(generation: 2, at: 1002.6, actualFrame: outsideTolerance, reliftCount: 0)
        )
        XCTAssertEqual(rejected.action, .abandon(.writeFailed))
        guard case let .abandoned(session) = rejected.state else {
            return XCTFail("Expected a final frame outside 2pt to abandon")
        }
        XCTAssertEqual(session.reason, .writeFailed)
    }

    func testAnimationMismatchDecisionPreservesEveryRecoveryPath() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )
        let manualFrame = CGRect(x: 140, y: 120, width: 900, height: 700)

        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: target),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .complete(actualFrame: target)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: midpoint),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .continueFromActual(actualFrame: midpoint)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: manualFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .clearSession(preservingFrame: manualFrame)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .restartFromNative(nativeFrame: visibleFrame, nextReliftCount: 1)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 1
            ),
            .reliftLimitReached(actualFrame: visibleFrame, reliftCount: 1)
        )
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .terminalWriteFailure,
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0
            ),
            .abandonWriteFailed
        )
    }

    func testTwentyObservedRestoresEachStartANewNonReliftSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 160, y: 120, width: 920, height: 720)
        var state: WindowLiftAvoidance.SessionState = .idle
        var generation: UInt64 = 0
        var now: TimeInterval = 1000

        for _ in 0..<20 {
            generation += 1
            now += 0.2
            let writeGeneration = generation
            var transition = WindowLiftAvoidance.reduce(
                state: state,
                event: .maximizedDetected(
                    generation: writeGeneration,
                    at: now,
                    nativeFrame: visibleFrame,
                    targetFrame: target
                )
            )
            XCTAssertEqual(
                transition.action,
                .write(
                    targetFrame: target,
                    rollbackFrame: visibleFrame,
                    generation: writeGeneration,
                    isRelift: false
                )
            )
            now += 0.6
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .writeFinished(
                    generation: writeGeneration,
                    at: now,
                    actualFrame: target,
                    reliftCount: 0
                )
            )

            generation += 1
            now += 0.1
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .nonMaximizedObserved(generation: generation, at: now, frame: manualFrame)
            )
            XCTAssertEqual(transition, .init(state: .idle, action: .clear))
            state = transition.state
        }
    }

    // MARK: - 경과 시간으로 앱의 재최대화와 사용자 조작 구분

    func testMaximizeReappearingAfterReassertWindowStartsFreshSession() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = completedLift(generation: 1, target: target).state  // settledAt 1000.6

        // 쓰기 완료 후 1.6초가 지난 최대화 감지는 사용자 조작으로 보고 새 세션 시작.
        let viaDetection = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .maximizedDetected(
                generation: 2,
                at: 1002.2,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            viaDetection.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: false)
        )
        guard case let .writing(freshAttempt) = viaDetection.state else {
            return XCTFail("Expected a fresh writing session")
        }
        XCTAssertEqual(freshAttempt.reliftCount, 0)
        XCTAssertEqual(freshAttempt.standoffRounds, 0)

        // 원래 프레임 관찰 경로도 올림·최대화 사이 반복만으로 새 세션 시작 가능.
        let viaObservation = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(generation: 2, at: 1002.2, frame: visibleFrame)
        )
        XCTAssertEqual(
            viaObservation.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: false)
        )
    }

    func testNativeSnapWithinWindowStillConsumesReliftBudget() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = completedLift(generation: 1, target: target).state  // settledAt 1000.6

        // 쓰기 완료 후 0.4초 안의 최대화 복귀는 앱의 재배치로 보고 재시도 횟수 사용.
        let transition = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .nonMaximizedObserved(generation: 2, at: 1001.0, frame: visibleFrame)
        )
        XCTAssertEqual(
            transition.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 2, isRelift: true)
        )
    }

    func testAbandonedExpiresAfterWindowAndCountsStandoffRound() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        ).state
        let abandoned = WindowLiftAvoidance.reduce(
            state: writing,
            event: .writeFailed(generation: 1, at: 1000.5, reliftCount: 0)
        ).state  // abandonedAt 1000.5

        // 재배치 판정 구간 안에서는 포기 상태와 최초 abandonedAt 유지.
        let held = WindowLiftAvoidance.reduce(
            state: abandoned,
            event: .maximizedDetected(
                generation: 2,
                at: 1001.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(held.action, .none)
        guard case let .abandoned(heldSession) = held.state else {
            return XCTFail("Expected abandoned to hold within the reassert window")
        }
        XCTAssertEqual(heldSession.abandonedAt, 1000.5)

        // 1001.6은 마지막 관찰에서 0.6초, 최초 abandonedAt에서 1.1초 경과.
        // 최초 포기 시각을 기준으로 재개하고 대치 횟수 증가.
        let reopened = WindowLiftAvoidance.reduce(
            state: held.state,
            event: .maximizedDetected(
                generation: 3,
                at: 1001.6,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(
            reopened.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 3, isRelift: false)
        )
        guard case let .writing(reopenedAttempt) = reopened.state else {
            return XCTFail("Expected an expired abandoned session to reopen")
        }
        XCTAssertEqual(reopenedAttempt.reliftCount, 0)
        XCTAssertEqual(reopenedAttempt.standoffRounds, 1)

        // 원래 프레임 관찰 경로에서도 포기 상태 만료 후 재개.
        let reopenedViaObservation = WindowLiftAvoidance.reduce(
            state: held.state,
            event: .nonMaximizedObserved(generation: 3, at: 1001.6, frame: visibleFrame)
        )
        guard case let .writing(observedAttempt) = reopenedViaObservation.state else {
            return XCTFail("Expected native observation to reopen an expired abandoned session")
        }
        XCTAssertEqual(observedAttempt.standoffRounds, 1)
    }

    func testStandoffRoundsCapLocksUntilExternalFrameResets() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 160, y: 120, width: 920, height: 720)

        func abandonedState(
            from state: WindowLiftAvoidance.SessionState,
            generation: UInt64,
            detectedAt: TimeInterval,
            failedAt: TimeInterval,
            expectedRounds: Int
        ) -> WindowLiftAvoidance.SessionState {
            let writing = WindowLiftAvoidance.reduce(
                state: state,
                event: .maximizedDetected(
                    generation: generation,
                    at: detectedAt,
                    nativeFrame: visibleFrame,
                    targetFrame: target
                )
            )
            guard case let .writing(attempt) = writing.state else {
                XCTFail("precondition failed: expected writing state")
                return writing.state
            }
            XCTAssertEqual(attempt.standoffRounds, expectedRounds)
            return WindowLiftAvoidance.reduce(
                state: writing.state,
                event: .writeFailed(generation: generation, at: failedAt, reliftCount: 0)
            ).state
        }

        // 최초 포기 뒤 두 번 재개하여 대치 횟수 2에 도달하면 세 번째 재개 차단.
        var state = abandonedState(
            from: .idle,
            generation: 1,
            detectedAt: 1000,
            failedAt: 1000.5,
            expectedRounds: 0
        )
        state = abandonedState(
            from: state,
            generation: 2,
            detectedAt: 1002.5,
            failedAt: 1003.0,
            expectedRounds: 1
        )
        state = abandonedState(
            from: state,
            generation: 3,
            detectedAt: 1005.0,
            failedAt: 1005.5,
            expectedRounds: 2
        )

        let locked = WindowLiftAvoidance.reduce(
            state: state,
            event: .maximizedDetected(
                generation: 4,
                at: 1008.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(locked.action, .none)
        guard case let .abandoned(lockedSession) = locked.state else {
            return XCTFail("Expected the standoff cap to lock the session")
        }
        XCTAssertEqual(lockedSession.standoffRounds, 2)

        // 외부 프레임 관찰로 세션을 지우면 다음 최대화부터 횟수 초기화.
        let cleared = WindowLiftAvoidance.reduce(
            state: locked.state,
            event: .nonMaximizedObserved(generation: 5, at: 1008.5, frame: manualFrame)
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))
        let fresh = WindowLiftAvoidance.reduce(
            state: cleared.state,
            event: .maximizedDetected(
                generation: 6,
                at: 1009.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        guard case let .writing(freshAttempt) = fresh.state else {
            return XCTFail("Expected a fresh session after external reset")
        }
        XCTAssertEqual(freshAttempt.standoffRounds, 0)
        XCTAssertEqual(freshAttempt.reliftCount, 0)
    }

    func testAnimationStallIsContinueNotRestart() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let midpoint = WindowLiftAvoidance.interpolatedFrame(
            from: visibleFrame,
            to: target,
            progress: 0.5
        )

        // 최초 프레임의 늦은 반영은 마지막 확인 위치와 같으므로 횟수 소모 없이 계속.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: visibleFrame
            ),
            .continueFromActual(actualFrame: visibleFrame)
        )
        // 애니메이션 중 확인 위치에서 원래 프레임으로 되돌아오면 앱 재배치로 보고 재시도.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: visibleFrame),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: midpoint
            ),
            .restartFromNative(nativeFrame: visibleFrame, nextReliftCount: 1)
        )
        // 중간 프레임이 마지막 확인 위치와 같으면 그대로 계속.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: midpoint),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: midpoint
            ),
            .continueFromActual(actualFrame: midpoint)
        )
        // 마지막 확인 위치와 같더라도 목표에 도착했으면 완료 우선.
        XCTAssertEqual(
            WindowLiftAvoidance.animationWriteFailureDecision(
                .initialFrameMismatch(actualFrame: target),
                nativeFrame: visibleFrame,
                targetFrame: target,
                reliftCount: 0,
                lastAcknowledgedFrame: target
            ),
            .complete(actualFrame: target)
        )
    }

    func testDetourReturnCountsAStandoffRoundAndStopsAtTheCap() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))

        let first = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .detourReturnObserved(
                generation: 1,
                at: 1000,
                nativeFrame: visibleFrame,
                targetFrame: target,
                standoffRounds: 0
            )
        )
        guard case let .writing(attempt) = first.state else {
            return XCTFail("Expected a lift that carries the standoff round")
        }
        XCTAssertEqual(attempt.standoffRounds, 1)
        XCTAssertEqual(attempt.reliftCount, 0)
        XCTAssertEqual(
            first.action,
            .write(targetFrame: target, rollbackFrame: visibleFrame, generation: 1, isRelift: false)
        )

        let capped = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .detourReturnObserved(
                generation: 2,
                at: 1002,
                nativeFrame: visibleFrame,
                targetFrame: target,
                standoffRounds: WindowLiftAvoidance.maximumStandoffRounds - 1
            )
        )
        XCTAssertEqual(capped.action, .abandon(.reliftLimitReached))
        guard case let .abandoned(session) = capped.state else {
            return XCTFail("Expected the cap to park the window without a write")
        }
        XCTAssertEqual(session.standoffRounds, WindowLiftAvoidance.maximumStandoffRounds)

        // 대치 횟수 상한에 도달하면 최대화가 오래 유지되어도 재개하지 않음.
        let later = WindowLiftAvoidance.reduce(
            state: capped.state,
            event: .maximizedDetected(generation: 3, at: 1030, nativeFrame: visibleFrame, targetFrame: target)
        )
        XCTAssertEqual(later.action, .none)
        // 외부 프레임 관찰로 현재 대치 종료.
        let cleared = WindowLiftAvoidance.reduce(
            state: later.state,
            event: .nonMaximizedObserved(
                generation: 4,
                at: 1031,
                frame: CGRect(x: 160, y: 120, width: 920, height: 720)
            )
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))
    }

    func testDetourReturnIsIgnoredOutsideIdleAndOnlyCountsWithinTheReassertWindow() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let lifted = WindowLiftAvoidance.SessionState.lifted(
            WindowLiftAvoidance.LiftedSession(
                generation: 1,
                nativeFrame: visibleFrame,
                adjustedFrame: target,
                reliftCount: 0,
                settledAt: 100,
                standoffRounds: 0
            )
        )
        let ignored = WindowLiftAvoidance.reduce(
            state: lifted,
            event: .detourReturnObserved(
                generation: 2,
                at: 100.5,
                nativeFrame: visibleFrame,
                targetFrame: target,
                standoffRounds: 0
            )
        )
        XCTAssertEqual(ignored, .init(state: lifted, action: .none))

        XCTAssertTrue(WindowLiftAvoidance.isDetourReturn(clearedAt: 100, at: 100.3))
        XCTAssertTrue(
            WindowLiftAvoidance.isDetourReturn(
                clearedAt: 100,
                at: 100 + WindowLiftAvoidance.appReassertWindow
            )
        )
        XCTAssertFalse(
            WindowLiftAvoidance.isDetourReturn(
                clearedAt: 100,
                at: 100 + WindowLiftAvoidance.appReassertWindow + 0.01
            )
        )
    }

    func testLockedStandoffStopsRetryingAndResetsOnlyOnExternalFrame() throws {
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        let manualFrame = CGRect(x: 160, y: 120, width: 920, height: 720)

        func failedSession(
            from state: WindowLiftAvoidance.SessionState,
            generation: UInt64,
            detectedAt: TimeInterval,
            failedAt: TimeInterval
        ) -> WindowLiftAvoidance.SessionState {
            let writing = WindowLiftAvoidance.reduce(
                state: state,
                event: .maximizedDetected(
                    generation: generation,
                    at: detectedAt,
                    nativeFrame: visibleFrame,
                    targetFrame: target
                )
            ).state
            return WindowLiftAvoidance.reduce(
                state: writing,
                event: .writeFailed(generation: generation, at: failedAt, reliftCount: 0)
            ).state
        }

        var state = failedSession(from: .idle, generation: 1, detectedAt: 1000, failedAt: 1000.5)
        state = failedSession(from: state, generation: 2, detectedAt: 1002.5, failedAt: 1003.0)
        state = failedSession(from: state, generation: 3, detectedAt: 1005.0, failedAt: 1005.5)
        // 대치 횟수는 상한에 도달하고 abandonedAt은 1005.5.

        // 상한 도달 후 14.5초가 지나도 포기 상태를 유지하고 쓰기 없음.
        // 주기적 재시도로 타일 창의 아래 변이 반복해서 움직이는 회귀 방지.
        let stillLocked = WindowLiftAvoidance.reduce(
            state: state,
            event: .maximizedDetected(
                generation: 4,
                at: 1020.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        XCTAssertEqual(stillLocked.action, .none)
        guard case let .abandoned(lockedSession) = stillLocked.state else {
            return XCTFail("Expected the standoff cap to keep the session locked, no slow retry")
        }
        XCTAssertEqual(lockedSession.standoffRounds, WindowLiftAvoidance.maximumStandoffRounds)

        // 최대화가 아닌 외부 프레임을 관찰해야 세션을 지우고 다음 횟수를 초기화.
        let cleared = WindowLiftAvoidance.reduce(
            state: stillLocked.state,
            event: .nonMaximizedObserved(generation: 5, at: 1021.0, frame: manualFrame)
        )
        XCTAssertEqual(cleared, .init(state: .idle, action: .clear))
        let fresh = WindowLiftAvoidance.reduce(
            state: cleared.state,
            event: .maximizedDetected(
                generation: 6,
                at: 1022.0,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        guard case let .writing(freshAttempt) = fresh.state else {
            return XCTFail("Expected a fresh session after the external reset")
        }
        XCTAssertEqual(freshAttempt.standoffRounds, 0)
        XCTAssertEqual(freshAttempt.reliftCount, 0)
    }

    func testUserPacedZoomToggleBetweenLiftedAndMaximizedAlwaysRelifts() throws {
        // 외부 프레임 없이 올림·최대화만 반복해도 사용자 간격이 1초를 넘으면 새 세션 시작.
        let target = try XCTUnwrap(geometry.adjustedFrame(for: visibleFrame))
        var state = completedLift(generation: 1, target: target).state
        var generation: UInt64 = 1
        var settledAt: TimeInterval = 1000.6

        for round in 0..<5 {
            // 사용자가 올린 위치를 보는 동안 목표 프레임 관찰.
            generation += 1
            var transition = WindowLiftAvoidance.reduce(
                state: state,
                event: .nonMaximizedObserved(generation: generation, at: settledAt + 1.0, frame: target)
            )
            XCTAssertEqual(transition.action, .none, "반복 \(round)에서 목표 프레임을 관찰하면 현재 세션을 유지해야 합니다.")

            // 쓰기 완료 후 재배치 판정 구간을 넘겨 원래 최대화 프레임으로 전환.
            generation += 1
            let reMaximizedAt = settledAt + 2.0
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .nonMaximizedObserved(generation: generation, at: reMaximizedAt, frame: visibleFrame)
            )
            XCTAssertEqual(
                transition.action,
                .write(
                    targetFrame: target,
                    rollbackFrame: visibleFrame,
                    generation: generation,
                    isRelift: false
                ),
                "반복 \(round)에서 사용자가 다시 최대화하면 새 세션을 시작해야 합니다."
            )

            // 쓰기 완료로 올림 상태에 들어간 뒤 다음 사용자 조작 반복.
            settledAt = reMaximizedAt + 0.6
            transition = WindowLiftAvoidance.reduce(
                state: transition.state,
                event: .writeFinished(
                    generation: generation,
                    at: settledAt,
                    actualFrame: target,
                    reliftCount: 0
                )
            )
            guard case let .lifted(session) = transition.state else {
                return XCTFail("round \(round): expected lifted state")
            }
            XCTAssertEqual(session.reliftCount, 0)
            XCTAssertEqual(session.standoffRounds, 0)
            state = transition.state
        }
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

    func testOlderGlobalDeadSnapshotCannotOverrideNewerTrackedObservation() {
        let tracked = WindowLiftAvoidance.WindowKey(pid: 100, cgWindowID: 7)
        let watermarks: [WindowLiftAvoidance.WindowKey: UInt64] = [tracked: 5]

        XCTAssertEqual(
            WindowLiftAvoidance.prunableDeadWindowKeys(
                tracked: [tracked],
                live: [],
                observationGeneration: 4,
                observationWatermarks: watermarks
            ),
            []
        )
        XCTAssertEqual(
            WindowLiftAvoidance.prunableDeadWindowKeys(
                tracked: [tracked],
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

    /// 기본 시각은 감지 1000초·쓰기 완료 1000.6초. 앱 재배치 판정은 완료 시각 기준.
    private func completedLift(
        generation: UInt64,
        target: CGRect,
        detectedAt: TimeInterval = 1000,
        settledAt: TimeInterval = 1000.6
    ) -> WindowLiftAvoidance.Transition {
        let writing = WindowLiftAvoidance.reduce(
            state: .idle,
            event: .maximizedDetected(
                generation: generation,
                at: detectedAt,
                nativeFrame: visibleFrame,
                targetFrame: target
            )
        )
        return WindowLiftAvoidance.reduce(
            state: writing.state,
            event: .writeFinished(
                generation: generation,
                at: settledAt,
                actualFrame: target,
                reliftCount: 0
            )
        )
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
