import CoreGraphics
import XCTest

final class PanelGeometryTests: XCTestCase {
    func testPanelScreenUsesCenterThenIntersectionForStackedDisplays() {
        let lower = CGRect(x: -960, y: -800, width: 960, height: 800)
        let upper = CGRect(x: -960, y: 0, width: 960, height: 800)
        let screens = [lower, upper]
        XCTAssertEqual(
            PanelGeometry.screen(
                forPanel: CGRect(x: -960, y: -2, width: 960, height: 30),
                screens: screens,
                activeScreen: lower,
                frame: { $0 }
            ),
            upper
        )
        XCTAssertEqual(
            PanelGeometry.screen(
                forPanel: CGRect(x: -1200, y: 80, width: 300, height: 30),
                screens: screens,
                activeScreen: lower,
                frame: { $0 }
            ),
            upper
        )
    }

    func testPanelScreenOnlyFallsBackToConnectedDisplays() {
        let a = CGRect(x: 0, y: 0, width: 900, height: 800)
        let b = CGRect(x: 900, y: 0, width: 900, height: 800)
        let removed = CGRect(x: 1800, y: 0, width: 900, height: 800)
        func resolve(_ screens: [CGRect], active: CGRect?) -> CGRect? {
            PanelGeometry.screen(forPanel: removed, screens: screens, activeScreen: active, frame: { $0 })
        }
        XCTAssertEqual(resolve([a, b], active: b), b)
        XCTAssertEqual(resolve([a, b], active: removed), a)
        XCTAssertEqual(resolve([a], active: nil), a)
        XCTAssertNil(resolve([], active: removed))
    }

    func testTaskWidthClampsRoundsAndRejectsNonFiniteValues() {
        for (raw, expected): (CGFloat, CGFloat) in [
            (-1, 100), (100, 100), (139.49, 139),
            (139.5, 140), (240, 240), (260, 260), (999, 260), (.nan, 171), (.infinity, 171),
        ] {
            XCTAssertEqual(WindowLabelWidth(clamping: raw).points, expected)
        }
        XCTAssertEqual(ChipLabelSizing.default.width.points, 171)
    }

    func testBarUsesFullScreenBoundsRegardlessOfVisibleFrameOrScale() {
        for scale: CGFloat in [1, 2] {
            for origin in [CGPoint.zero, CGPoint(x: -1512, y: -640), CGPoint(x: -488, y: 982)] {
                let bounds = CGRect(origin: origin, size: CGSize(width: 1512, height: 982))
                for usable in [bounds, bounds.insetBy(dx: 80, dy: 24)] {
                    let display = screen(frame: bounds, visibleFrame: usable)
                    for height in 24...48 {
                        let dock = PanelGeometry.dockTargetFrame(
                            on: display,
                            height: DockPanelHeight(clamping: CGFloat(height))
                        )
                        XCTAssertEqual(dock.origin, origin)
                        XCTAssertEqual(dock.width * scale, bounds.width * scale)
                        XCTAssertEqual(dock.maxY - origin.y, CGFloat(height))
                    }
                    XCTAssertEqual(PanelGeometry.dockTargetFrame(on: display).height, 30)
                }
            }
        }
    }

    func testHeightMigrationAndClamp() {
        XCTAssertEqual(DockPanelHeight.native.points, ChipPillMetrics.chipHeight)
        for (raw, expected): (CGFloat, CGFloat) in [
            (-1, 24), (24, 24), (30.49, 30), (30.5, 31),
            (46, 46), (48, 48), (54, 48), (120, 48), (.nan, 30), (.infinity, 30),
        ] {
            XCTAssertEqual(DockPanelHeight(clamping: raw).points, expected)
        }
        for (tier, expected): (String, CGFloat) in [("small", 46), ("medium", 48), ("large", 48), ("extraLarge", 48)] {
            XCTAssertEqual(DockPanelHeight.migratingLegacyTier(rawValue: tier)?.points, expected)
        }
        XCTAssertNil(DockPanelHeight.migratingLegacyTier(rawValue: "other"))
    }

    func testPreviewKeepsPagerCenteredAtEitherEdgeAndClampsToAvailableHeight() throws {
        let display = screen(frame: CGRect(x: -800, y: 40, width: 800, height: 300), safeAreaTop: 32)
        func frame(_ x: CGFloat, _ y: CGFloat, _ size: CGSize) -> CGRect? {
            WindowPreviewGeometry.panelFrame(
                sizes: [size],
                pageSize: 1,
                hasPager: true,
                anchor: CGRect(x: x, y: y, width: 36, height: 30),
                on: display
            )
        }
        let portrait = CGSize(width: 160, height: 288)
        let landscape = CGSize(width: 264, height: 176)
        for x in [CGFloat(-800), -36] {
            let narrow = try XCTUnwrap(frame(x, 40, portrait))
            let wide = try XCTUnwrap(frame(x, 40, landscape))
            XCTAssertEqual(narrow.midX, wide.midX)
            XCTAssertEqual(narrow.minY, wide.minY)
            XCTAssertEqual(narrow.maxY, display.topUsableY)
            XCTAssertTrue(display.visibleFrame.insetBy(dx: 8, dy: 0).contains(wide))
        }
        XCTAssertNil(frame(-400, 183, portrait))
        XCTAssertNil(frame(20, 40, portrait))
    }

    func testWindowTitleTooltipAnchorsVisibleBubbleAbovePillAndCenters() {
        let screen = screen(frame: CGRect(x: 0, y: 0, width: 1512, height: 982))
        let anchor = CGRect(x: 700, y: 20, width: 160, height: 34)
        let frame = PanelGeometry.windowTitleTooltipTargetFrame(
            anchorVisibleRect: anchor,
            size: CGSize(width: 300, height: 60),
            tipGap: WindowTitleTooltipStyle.native.tipGap,
            on: screen
        )
        let bubble = frame.insetBy(
            dx: PanelGeometry.windowTitleTooltipShadowPadding,
            dy: PanelGeometry.windowTitleTooltipShadowPadding
        )

        XCTAssertEqual(bubble.minY, anchor.maxY + WindowTitleTooltipStyle.native.tipGap)
        XCTAssertEqual(bubble.midX, anchor.midX)
    }

    func testWindowTitleTooltipClampsVisibleBubbleInsideNonZeroScreenEdges() {
        let screen = screen(frame: CGRect(x: -1512, y: 982, width: 1512, height: 982))
        let size = CGSize(width: 300, height: 60)
        let left = PanelGeometry.windowTitleTooltipTargetFrame(
            anchorVisibleRect: CGRect(x: screen.frame.minX, y: 1000, width: 40, height: 30),
            size: size,
            tipGap: WindowTitleTooltipStyle.native.tipGap,
            on: screen
        ).insetBy(
            dx: PanelGeometry.windowTitleTooltipShadowPadding,
            dy: PanelGeometry.windowTitleTooltipShadowPadding
        )
        let right = PanelGeometry.windowTitleTooltipTargetFrame(
            anchorVisibleRect: CGRect(x: screen.frame.maxX - 40, y: 1000, width: 40, height: 30),
            size: size,
            tipGap: WindowTitleTooltipStyle.native.tipGap,
            on: screen
        ).insetBy(
            dx: PanelGeometry.windowTitleTooltipShadowPadding,
            dy: PanelGeometry.windowTitleTooltipShadowPadding
        )

        XCTAssertEqual(left.minX, screen.frame.minX + PanelGeometry.windowTitleTooltipScreenMargin)
        XCTAssertEqual(right.maxX, screen.frame.maxX - PanelGeometry.windowTitleTooltipScreenMargin)
    }

    func testWindowTitleTooltipRespectsTopUsableY() {
        let screen = PanelScreenGeometry(
            frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
            visibleFrame: CGRect(x: 0, y: 0, width: 1512, height: 920),
            safeAreaTop: 0
        )
        let frame = PanelGeometry.windowTitleTooltipTargetFrame(
            anchorVisibleRect: CGRect(x: 700, y: 900, width: 100, height: 30),
            size: CGSize(width: 300, height: 60),
            tipGap: WindowTitleTooltipStyle.native.tipGap,
            on: screen
        )
        let bubble = frame.insetBy(
            dx: PanelGeometry.windowTitleTooltipShadowPadding,
            dy: PanelGeometry.windowTitleTooltipShadowPadding
        )

        XCTAssertEqual(bubble.maxY, screen.topUsableY)
    }

    private func screen(frame: CGRect, visibleFrame: CGRect? = nil, safeAreaTop: CGFloat = 0) -> PanelScreenGeometry {
        PanelScreenGeometry(frame: frame, visibleFrame: visibleFrame ?? frame, safeAreaTop: safeAreaTop)
    }
}
