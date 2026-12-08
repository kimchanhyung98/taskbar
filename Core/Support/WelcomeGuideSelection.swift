import Foundation

/// 첫 실행의 작업표시줄 테마와 선택한 시스템 Dock 권장 설정.
struct WelcomeGuideSelection: Equatable {
    var theme: TaskbarTheme?
    var hidesDock: Bool
    var usesScaleMinimizeEffect: Bool
    var minimizesIntoAppIcon: Bool

    /// 작업표시줄 테마는 그대로 두고 시스템 Dock의 권장 옵션만 선택.
    static let recommended = WelcomeGuideSelection(initialTheme: nil, showsDockRecommendations: true)

    var isEmpty: Bool { theme == nil && !hidesDock && !usesScaleMinimizeEffect && !minimizesIntoAppIcon }

    var requiresThemeResetConfirmation: Bool { theme == .windows10 || theme == .windows11 }
}

/// 一次推荐设置写入要动哪几项。`autoHideDelay == nil` 表示**完全不碰** `autohide` /
/// `autohide-delay`——不是「写个默认值」，两者对四象限回读的含义完全不同。
struct NativeDockRecommendations: Equatable {
    var autoHideDelay: Double?
    var minimizeEffectScale: Bool
    var minimizeIntoAppIcon: Bool

    var isEmpty: Bool { autoHideDelay == nil && !minimizeEffectScale && !minimizeIntoAppIcon }
}

extension WelcomeGuideSelection {
    init(initialTheme: TaskbarTheme?, showsDockRecommendations: Bool) {
        self.init(
            theme: initialTheme,
            hidesDock: showsDockRecommendations,
            usesScaleMinimizeEffect: showsDockRecommendations,
            minimizesIntoAppIcon: showsDockRecommendations
        )
    }

    /// 勾选 → 要写哪几个键。**这一步是整条链上最容易把两个最小化选项接反的地方**，所以独立成
    /// 纯函数并单测（`WelcomeGuideDecisionTests`）；只测 `NativeDockRecommendations` 抓不到接反。
    ///
    /// - Parameter hideDelay: 勾了「隐藏系统 Dock」时落哪一档，由调用方传
    ///   `AppSettingsStore.neverWakeDelay`——Core 不该认识 App 层的常量。
    func recommendations(hideDelay: Double) -> NativeDockRecommendations {
        NativeDockRecommendations(
            autoHideDelay: hidesDock ? hideDelay : nil,
            minimizeEffectScale: usesScaleMinimizeEffect,
            minimizeIntoAppIcon: minimizesIntoAppIcon
        )
    }
}
