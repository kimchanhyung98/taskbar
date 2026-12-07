import Foundation

enum DockTintBase: Equatable {
    case white, black
}

struct DockTint: Equatable {
    let base: DockTintBase
    let opacity: Double

    static func white(_ opacity: Double) -> DockTint { .init(base: .white, opacity: opacity) }
    static func black(_ opacity: Double) -> DockTint { .init(base: .black, opacity: opacity) }
}

struct DockShadow: Equatable {
    let tint: DockTint
    let radius: CGFloat
    let y: CGFloat

}

/// 시스템 밝기에 맞춰 작업표시줄·창 항목·도구 설명에 함께 적용하는 색과 투명도.
struct DockThemeTokens: Equatable {
    let backgroundWhite: Double
    let focusedSlot: DockTint
    let hoveredSlot: DockTint
    let labelActive: DockTint
    let labelInactive: DockTint
    let tooltipPlateWhite: Double
    let tooltipPlateOpacity: Double
    let tooltipText: DockTint
    let tooltipRim: DockTint
    let tooltipShadow: DockShadow

    /// 투명도를 최대로 높여도 글자를 읽을 수 있도록 바 색을 일부 유지.
    static func barOpacity(transparency: Double) -> Double {
        1 - min(max(transparency, 0), 100) * 0.005
    }

    static let light = DockThemeTokens(
        backgroundWhite: 232.0 / 255,
        focusedSlot: .white(0.96),
        hoveredSlot: .white(0.55),
        labelActive: .black(0.90),
        labelInactive: .black(0.66),
        tooltipPlateWhite: 0.965,
        tooltipPlateOpacity: 0.70,
        tooltipText: .black(0.85),
        tooltipRim: .white(0.45),
        tooltipShadow: DockShadow(tint: .black(0.14), radius: 5, y: 2)
    )

    static let dark = DockThemeTokens(
        backgroundWhite: 28.0 / 255,
        focusedSlot: .black(0.45),
        hoveredSlot: .white(0.08),
        labelActive: .white(0.95),
        labelInactive: .white(0.75),
        tooltipPlateWhite: 105.0 / 255,
        tooltipPlateOpacity: 0.41,
        tooltipText: .white(0.96),
        tooltipRim: .white(0.12),
        tooltipShadow: DockShadow(tint: .black(0.25), radius: 5, y: 2)
    )
}
