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

/// autoHideDelay가 nil이면 시스템 autohide와 autohide-delay 키를 모두 보존.
struct NativeDockRecommendations: Equatable {
    var autoHideDelay: Double?
    var minimizeEffectScale: Bool
    var minimizeIntoAppIcon: Bool

    var minimizeEffect: DockMinimizeEffect? = nil
    var minimizeIntoApplication: Bool? = nil
    var position: NativeDockPosition? = nil

    var isEmpty: Bool {
        autoHideDelay == nil && !minimizeEffectScale && !minimizeIntoAppIcon
            && minimizeEffect == nil && minimizeIntoApplication == nil && position == nil
    }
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

    /// 선택을 Dock 설정 쓰기로 변환. 숨김을 선택한 경우에만 호출자가 지정한 지연값 사용.
    func recommendations(hideDelay: Double) -> NativeDockRecommendations {
        NativeDockRecommendations(
            autoHideDelay: hidesDock ? hideDelay : nil,
            minimizeEffectScale: usesScaleMinimizeEffect,
            minimizeIntoAppIcon: minimizesIntoAppIcon
        )
    }
}

enum NativeDockPosition: String, CaseIterable {
    case left, bottom, right

    var displayName: String {
        switch self {
        case .left: return String(localized: "Dock on left")
        case .bottom: return String(localized: "Dock at bottom")
        case .right: return String(localized: "Dock on right")
        }
    }
}

enum DockMinimizeEffect: String, CaseIterable {
    case genie, scale
    var displayName: String {
        self == .genie ? String(localized: "Genie Effect") : String(localized: "Scale Effect")
    }
}

struct DockMinimizePreferences: Equatable {
    var effect: DockMinimizeEffect
    var intoApplication: Bool
}
