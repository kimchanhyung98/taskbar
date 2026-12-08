import XCTest

final class FullscreenClassificationTests: XCTestCase {
    private let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)

    func testFullscreenDisplayRechecksWhenMovingOrReplacingAScreenAtTheSameCoordinates() {
        var display = FullscreenPanelDisplayTracker()
        XCTAssertTrue(display.move(to: 1, frame: screen))
        XCTAssertFalse(display.move(to: 1, frame: screen))
        XCTAssertTrue(display.move(to: 2, frame: screen))
        XCTAssertTrue(display.move(to: 2, frame: screen.offsetBy(dx: 500, dy: 0)))
        XCTAssertTrue(display.move(to: nil, frame: nil))
        XCTAssertFalse(display.move(to: nil, frame: nil))
        XCTAssertTrue(display.move(to: 2, frame: screen))
    }

    @MainActor
    func testWakeWaitsForTheBarToMoveAndKeepsItsDisplaySwitchTimer() {
        XCTAssertFalse(
            EdgeAutoHideRuntimeRules.shouldScheduleWake(
                onPanelScreen: false,
                existingRequiresHotZone: nil,
                requiresHotZone: true
            )
        )
        XCTAssertTrue(
            EdgeAutoHideRuntimeRules.shouldScheduleWake(
                onPanelScreen: true,
                existingRequiresHotZone: nil,
                requiresHotZone: false
            )
        )
        XCTAssertFalse(
            EdgeAutoHideRuntimeRules.shouldScheduleWake(
                onPanelScreen: true,
                existingRequiresHotZone: false,
                requiresHotZone: true
            )
        )
        XCTAssertTrue(
            EdgeAutoHideRuntimeRules.shouldScheduleWake(
                onPanelScreen: true,
                existingRequiresHotZone: true,
                requiresHotZone: false
            )
        )
    }

    // AXFullScreen이 없는 화면 크기의 AXSystemDialog도 프레임으로 전체 화면 판정.
    // 활성 앱 변경 없이 닫히는 오버레이는 OverlayWindowWatch로 숨김 해제.
    func testScreenSizedOverlayWithoutAXFlagIsFullscreen() {
        XCTAssertEqual(
            FullscreenWindowClassifier.classify(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: 1000,
                screenCGFrame: screen
            ),
            .fullscreen
        )
    }

    func testOverlayWatchKeepsWaitingWhileTheWindowStillCoversTheScreen() {
        XCTAssertFalse(OverlayWindowWatch.shouldRecheck(isOnscreen: true, bounds: screen, screenCGFrame: screen))
        let nudged = screen.insetBy(dx: 2, dy: 2)
        XCTAssertFalse(OverlayWindowWatch.shouldRecheck(isOnscreen: true, bounds: nudged, screenCGFrame: screen))
    }

    func testOverlayWatchRechecksWhenTheWindowIsGoneOrOrderedOut() {
        XCTAssertTrue(OverlayWindowWatch.shouldRecheck(isOnscreen: nil, bounds: nil, screenCGFrame: screen))
        XCTAssertTrue(OverlayWindowWatch.shouldRecheck(isOnscreen: false, bounds: screen, screenCGFrame: screen))
        XCTAssertTrue(OverlayWindowWatch.shouldRecheck(isOnscreen: true, bounds: nil, screenCGFrame: screen))
    }

    func testOverlayWatchRechecksWhenTheWindowStopsCoveringTheScreen() {
        let shrunk = CGRect(x: 100, y: 80, width: 1200, height: 800)
        XCTAssertTrue(OverlayWindowWatch.shouldRecheck(isOnscreen: true, bounds: shrunk, screenCGFrame: screen))
        let moved = screen.offsetBy(dx: 1512, dy: 0)
        XCTAssertTrue(OverlayWindowWatch.shouldRecheck(isOnscreen: true, bounds: moved, screenCGFrame: screen))
    }

    // Finder 데스크톱의 AXScrollArea는 화면과 크기가 같아도 전체 화면에서 제외.
    func testDesktopPseudoWindowWithExactScreenFrameIsNotFullscreen() {
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXScrollArea",
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    func testUnreadableRoleIsNotFullscreenEvenWithExactScreenFrame() {
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: nil,
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    func testUnreadableRoleIsNotFullscreenEvenWithAXFullscreenFlag() {
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: nil,
                isAXFullscreen: true,
                windowFrame: nil,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    func testNativeFullscreenWindowIsFullscreen() {
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: screen,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    func testNativeFullscreenWithUnreadableFrameIsFullscreen() {
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: nil,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    func testNativeFullscreenOnAnotherScreenIsNotFullscreenHere() {
        let otherScreen = CGRect(x: 1512, y: -200, width: 1920, height: 1080)
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: otherScreen,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    // 네이티브 분할 화면은 폭이 절반이어도 AXFullScreen이 참이면 전체 화면으로 판정.
    func testSplitViewTileOnThisScreenIsFullscreen() {
        let leftTile = CGRect(x: 0, y: 20, width: 754, height: 962)
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: leftTile,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
        let rightTile = CGRect(x: 756, y: 20, width: 756, height: 962)
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: rightTile,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    // 대부분이 이웃 화면에 있는 창은 현재 화면에 조금 걸쳐도 현재 화면의 전체 화면에서 제외.
    func testFullscreenWindowMostlyOnNeighborScreenIsNotFullscreenHere() {
        let mostlyElsewhere = CGRect(x: 1480, y: -200, width: 1920, height: 1080)
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: mostlyElsewhere,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    // 일반 데스크톱의 반쪽 타일 창은 AXFullScreen이 거짓이므로 작업표시줄 숨김 대상에서 제외.
    func testDesktopTiledHalfWindowIsNotFullscreen() {
        let tiled = CGRect(x: 756, y: 20, width: 756, height: 962)
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: tiled,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    // AXFullScreen이 없는 테두리 없는 창도 화면과 프레임이 같으면 전체 화면으로 판정.
    func testBorderlessScreenSizedWindowIsFullscreen() {
        let nearScreen = screen.insetBy(dx: 2, dy: 2)
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: nearScreen,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    // 데스크톱 레이어의 보조 앱 창은 화면과 크기가 같아도 프레임 기반 전체 화면에서 제외.
    func testScreenSizedWindowBelowNormalLayerIsNotFullscreen() {
        let desktopIconLayer = Int(CGWindowLevelForKey(.desktopIconWindow)) + 1
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: desktopIconLayer,
                screenCGFrame: screen
            )
        )
        XCTAssertEqual(
            FullscreenWindowClassifier.classify(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: -1,
                screenCGFrame: screen
            ),
            .windowed
        )
    }

    // 레이어 조회 실패와 일반 레이어 위의 창은 기존 프레임 기반 판정 유지.
    func testScreenSizedWindowWithUnknownOrRaisedLayerIsFullscreen() {
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: nil,
                screenCGFrame: screen
            )
        )
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: screen,
                windowLayer: Int(CGWindowLevelForKey(.screenSaverWindow)),
                screenCGFrame: screen
            )
        )
    }

    // 레이어 조건은 프레임 기반 판정에만 적용, 네이티브 전체 화면 플래그는 우선.
    func testNativeFullscreenFlagIgnoresLayer() {
        XCTAssertTrue(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: true,
                windowFrame: screen,
                windowLayer: -1,
                screenCGFrame: screen
            )
        )
    }

    func testOrdinaryWindowIsNotFullscreen() {
        let partial = CGRect(x: 253, y: 125, width: 1127, height: 689)
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: partial,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    func testRealWindowWithUnreadableFrameIsNotFullscreen() {
        XCTAssertFalse(
            FullscreenWindowClassifier.isFullscreen(
                role: "AXWindow",
                isAXFullscreen: false,
                windowFrame: nil,
                windowLayer: 0,
                screenCGFrame: screen
            )
        )
    }

    // MARK: - 창이 속한 데스크톱 확인

    func testMembershipIsHealthyWhenWindowCoversEveryDesktop() {
        XCTAssertEqual(
            AllSpacesMembership.missingSpaceIDs(windowSpaceIDs: [1, 3, 1020], desktopSpaceIDs: [1, 3, 1020]),
            []
        )
    }

    // 전체 화면 종료 후 현재 데스크톱만 남으면 누락된 다른 데스크톱 소속 복구.
    func testMembershipCollapsedToCurrentDesktopIsReported() {
        XCTAssertEqual(
            AllSpacesMembership.missingSpaceIDs(windowSpaceIDs: [1], desktopSpaceIDs: [1, 3, 1020]),
            [3, 1020]
        )
    }

    // 진입 중 전체 화면 Space 소속이 추가되어도 일반 데스크톱 소속이 남아 있으면 정상.
    func testExtraFullscreenSpaceMembershipIsNotAProblem() {
        XCTAssertEqual(
            AllSpacesMembership.missingSpaceIDs(windowSpaceIDs: [1, 3, 1013], desktopSpaceIDs: [1, 3]),
            []
        )
    }

    // 데스크톱이 하나뿐이면 누락 복구를 시작하지 않음.
    func testSingleDesktopNeverReportsMissing() {
        XCTAssertEqual(
            AllSpacesMembership.missingSpaceIDs(windowSpaceIDs: [], desktopSpaceIDs: [1]),
            []
        )
    }

    func testEmptyDesktopListNeverReportsMissing() {
        XCTAssertEqual(
            AllSpacesMembership.missingSpaceIDs(windowSpaceIDs: [1], desktopSpaceIDs: []),
            []
        )
    }

    // 소속 복구 실패는 재시도하되 최대 횟수 제한.
    func testRepairRetriesAreBounded() {
        XCTAssertTrue(AllSpacesMembership.shouldRetry(attempt: 0))
        XCTAssertTrue(AllSpacesMembership.shouldRetry(attempt: 2))
        XCTAssertFalse(AllSpacesMembership.shouldRetry(attempt: 3))
        XCTAssertFalse(AllSpacesMembership.shouldRetry(attempt: 4))
    }
}
