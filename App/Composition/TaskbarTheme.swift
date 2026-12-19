import Foundation

enum TaskbarCombineMode: String, CaseIterable, Codable {
    case always
    case whenFull
    case never
}

enum TaskbarAlignment: String, CaseIterable, Codable {
    case left
    case center
}

enum WindowPreviewLayout: String, CaseIterable, Codable {
    case horizontal
    case single

    var displayName: String {
        switch self {
        case .horizontal: return String(localized: "Horizontal cards")
        case .single: return String(localized: "Single card")
        }
    }
}

/// 단계형 마우스 휠 한 칸의 가로 이동 배율. 기본값은 기존 56pt 이동 유지.
enum StripWheelSpeed: String, CaseIterable, Codable {
    case slow
    case normal
    case fast

    var multiplier: CGFloat {
        switch self {
        case .slow: return 0.5
        case .normal: return 1
        case .fast: return 2
        }
    }

    var displayName: String {
        switch self {
        case .slow: return String(localized: "Slow")
        case .normal: return String(localized: "Normal")
        case .fast: return String(localized: "Fast")
        }
    }
}

enum TaskbarTheme: String, CaseIterable, Identifiable, Codable {
    case recommended
    case windows10
    case windows11

    var id: String { rawValue }

    static let `default` = TaskbarTheme.recommended

    var barHeight: DockPanelHeight { self == .windows11 ? DockPanelHeight(clamping: 40) : .native }
    var alignment: TaskbarAlignment { self == .windows11 ? .center : .left }
    var groupsTasksByApp: Bool { self != .windows10 }
    var overflowMode: TaskbarOverflowMode { self == .windows10 ? .scroll : .menu }
    var pinnedColumns: Int { self == .windows10 ? 3 : 5 }

    var layoutDescription: String {
        switch self {
        case .recommended:
            return String(localized: "Left-aligned taskbar on the main display, with window previews off.")
        case .windows10: return String(localized: "Left-aligned taskbar with grouped apps and Start menu tiles.")
        case .windows11: return String(localized: "Centered taskbar with icons and a grid of pinned apps.")
        }
    }

    var displayName: String {
        switch self {
        case .recommended: return String(localized: "Recommended")
        case .windows10: return String(localized: "Windows 10")
        case .windows11: return String(localized: "Windows 11")
        }
    }
}

/// 테마 복원과 사용자 설정 표시가 같은 값들을 기준으로 판정한다.
struct TaskbarThemePreferences: Equatable, Codable {
    let height: DockPanelHeight
    let alignment: TaskbarAlignment
    let combine: TaskbarCombineMode
    let showsTitles: Bool
    let groupsByApp: Bool
    let overflow: TaskbarOverflowMode
    let columns: Int
    let startIcon: String
    let generalLift: Bool
    let previews: Bool
    let previewLayout: WindowPreviewLayout?
    let labelWidth: WindowLabelWidth
    let titleFontSize: Int
    let transparency: Int
    let glass: Bool
    let desktopScope: TaskbarDesktopScope
    let placement: TaskbarScreenPlacement
    let buttonScope: TaskbarDisplayButtonScope
    let appearance: AppearanceMode
    let menuBarIcon: Bool
    let marksWindowState: Bool
    let badges: Bool
    let badgeAttention: Bool
    let menuScale: Int
    let menuFontSize: Int
    let recentLimit: Int
    let recentApps: Bool
    let frequentApps: Bool
    let windowLift: Bool
    let fullscreenIntent: Bool
    /// 이전 구성 파일과 호환되도록 선택값으로 저장. 누락은 켜기로 적용.
    let frontClickMinimizes: Bool?
    /// 이전 구성 파일과 호환되도록 선택값으로 저장. 누락은 기본 속도로 적용.
    let wheelSpeed: StripWheelSpeed?
    /// 이전 구성 파일은 고정 아이콘을 드래그할 수 있도록 잠금 해제.
    let pinnedAppOrderLocked: Bool?
    let lastEdgeDelay: Double
    let edgeDelay: Double

    init(theme: TaskbarTheme) {
        height = theme.barHeight
        alignment = theme.alignment
        combine = .always
        showsTitles = false
        groupsByApp = theme.groupsTasksByApp
        overflow = theme.overflowMode
        columns = theme.pinnedColumns
        switch theme {
        case .recommended: startIcon = AppSettingsStore.defaultStartIcon
        case .windows10: startIcon = "win10"
        case .windows11: startIcon = "win11"
        }
        generalLift = false
        previews = theme != .recommended
        previewLayout = .horizontal
        labelWidth = .default
        titleFontSize = 12
        transparency = 50
        glass = true
        desktopScope = .currentDesktop
        placement = theme == .recommended ? .mainDisplay : .allScreens
        buttonScope = .allDisplays
        appearance = .system
        menuBarIcon = true
        marksWindowState = false
        badges = true
        badgeAttention = true
        menuScale = 100
        menuFontSize = 13
        recentLimit = 5
        recentApps = true
        frequentApps = theme == .windows10
        windowLift = true
        fullscreenIntent = true
        frontClickMinimizes = true
        wheelSpeed = .normal
        pinnedAppOrderLocked = false
        lastEdgeDelay = AppSettingsStore.defaultEnabledEdgeAutoHideDelay
        edgeDelay = AppSettingsStore.firstRunEdgeAutoHideDelay
    }

    @MainActor init(store: AppSettingsStore) {
        height = store.dockPanelHeight
        alignment = store.taskbarAlignment
        combine = store.taskbarCombineMode
        showsTitles = store.showsTaskTitles
        groupsByApp = store.groupTasksByApp
        overflow = store.taskbarOverflowMode
        columns = store.startMenuColumns
        startIcon = store.startIcon
        generalLift = store.generalWindowLiftEnabled
        previews = store.windowPreviewsEnabled
        previewLayout = store.windowPreviewLayout
        labelWidth = store.windowLabelWidth
        titleFontSize = store.titleFontSize
        transparency = store.taskbarTransparency
        glass = store.usesGlassBackground
        desktopScope = store.taskbarDesktopScope
        placement = store.taskbarScreenPlacement
        buttonScope = store.displayButtonScope
        appearance = store.appearanceMode
        menuBarIcon = store.showMenuBarIcon
        marksWindowState = store.marksWindowState
        badges = store.showsBadges
        badgeAttention = store.badgeAttentionEnabled
        menuScale = store.startMenuScale
        menuFontSize = store.startMenuFontSize
        recentLimit = store.recentAppLimit
        recentApps = store.showRecentApps
        frequentApps = store.showFrequentApps
        windowLift = store.windowLiftEnabled
        fullscreenIntent = store.fullscreenIntentEnabled
        frontClickMinimizes = store.minimizesFrontWindowOnClick
        wheelSpeed = store.stripWheelSpeed
        pinnedAppOrderLocked = store.pinnedAppOrderLocked
        lastEdgeDelay = store.lastEnabledEdgeAutoHideDelay
        edgeDelay = store.edgeAutoHideDelay
    }
}

extension AppSettingsStore {
    var isThemeCustomized: Bool {
        if let shortcut = edgeToggleShortcut {
            let standard = GlobalHotKeyShortcut.edgeAutoHideMode
            if shortcut.keyCode != standard.keyCode || shortcut.carbonModifiers != standard.carbonModifiers {
                return true
            }
        }
        return startMenuPreferences != StartMenuPreferences() || startMenuShortcut != nil
            || TaskbarThemePreferences(store: self) != TaskbarThemePreferences(theme: theme)
    }
}
