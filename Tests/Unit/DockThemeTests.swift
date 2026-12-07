import XCTest

final class DockThemeTests: XCTestCase {
    private let theme = DockThemeTokens.light
    private let dark = DockThemeTokens.dark

    func testResolvedColumnFollowsTheColourScheme() {
        XCTAssertEqual(DockThemeTokens.resolved(for: .light), .light)
        XCTAssertEqual(DockThemeTokens.resolved(for: .dark), .dark)
    }

    func testTooltipPlateMatchesTheMeasuredNativeBubble() {
        func composite(over background: Double) -> Double {
            theme.tooltipPlateOpacity * theme.tooltipPlateWhite * 255
                + (1 - theme.tooltipPlateOpacity) * background
        }
        XCTAssertEqual(composite(over: 0), 173, accuracy: 6, "黑底实测 173")
        XCTAssertEqual(composite(over: 145), 216, accuracy: 6, "绿壁纸底实测 216")
        XCTAssertEqual(composite(over: 235), 247, accuracy: 6, "浅色窗口底实测 247（2026-08-17 新增第三点）")
        XCTAssertLessThan(theme.tooltipPlateOpacity, 0.85)
    }

    func testTooltipRimIsBrighterThanItsFill() {
        XCTAssertEqual(theme.tooltipRim.base, .white, "暗边等于没有边")
        func fill(over background: Double) -> Double {
            theme.tooltipPlateOpacity * theme.tooltipPlateWhite * 255
                + (1 - theme.tooltipPlateOpacity) * background
        }
        func rim(over background: Double) -> Double {
            let f = fill(over: background)
            return f + theme.tooltipRim.opacity * (255 - f)
        }
        XCTAssertEqual(rim(over: 0), 209, accuracy: 6)
        XCTAssertEqual(rim(over: 145), 235, accuracy: 6)
        XCTAssertGreaterThan(rim(over: 0) - fill(over: 0), 20)
        XCTAssertGreaterThan(rim(over: 145) - fill(over: 145), 12)
    }

    func testDarkTooltipPlateContrast() {
        func composite(over background: Double) -> Double {
            dark.tooltipPlateOpacity * dark.tooltipPlateWhite * 255 + (1 - dark.tooltipPlateOpacity) * background
        }
        XCTAssertEqual(composite(over: 35), 64, accuracy: 4)
        XCTAssertEqual(composite(over: 219), 172, accuracy: 4)
        XCTAssertEqual(dark.tooltipRim.base, .white)
    }

    func testFlatBarAndFocusedSlotFollowAppearance() {
        XCTAssertGreaterThan(theme.backgroundWhite, dark.backgroundWhite)
        XCTAssertEqual(theme.focusedSlot.base, .white)
        XCTAssertEqual(dark.focusedSlot.base, .black)
        XCTAssertEqual(DockThemeTokens.barOpacity(transparency: 0), 1)
        XCTAssertEqual(DockThemeTokens.barOpacity(transparency: 50), 0.75)
        XCTAssertEqual(DockThemeTokens.barOpacity(transparency: 100), 0.50)
    }

    func testAllOpacitiesAreInRange() {
        for column in [theme, dark] {
            for tint in [
                column.focusedSlot, column.hoveredSlot, column.labelActive, column.labelInactive,
            ] {
                XCTAssertTrue((0...1).contains(tint.opacity))
            }
        }
    }

    func testTitlesKeepTheContrastFloorOnEachColumnsWorstBackdrop() {
        for (column, wallpaper) in [(theme, 0.0), (dark, 255.0)] {
            let opacity = DockThemeTokens.barOpacity(transparency: 100)
            let bar = 255 * column.backgroundWhite * opacity + wallpaper * (1 - opacity)
            for background in [
                bar, Self.composite(column.focusedSlot, over: bar),
                Self.composite(column.hoveredSlot, over: bar),
            ] {
                let active = Self.composite(column.labelActive, over: background)
                let inactive = Self.composite(column.labelInactive, over: background)
                XCTAssertGreaterThanOrEqual(Self.contrast(active, background), 2.8)
                XCTAssertGreaterThanOrEqual(Self.contrast(inactive, background), 2.3)
            }
        }
    }

    private static func composite(_ tint: DockTint, over background: Double) -> Double {
        let base: Double = tint.base == .white ? 255 : 0
        return background * (1 - tint.opacity) + base * tint.opacity
    }

    private static func relativeLuminance(_ level: Double) -> Double {
        let c = level / 255
        return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }

    private static func contrast(_ a: Double, _ b: Double) -> Double {
        let la = relativeLuminance(a)
        let lb = relativeLuminance(b)
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
