import Combine
import Foundation
import SwiftUI

/// 앱 전체에 적용할 테마. 저장한 rawValue는 버전 간에 유지.
enum AppearanceMode: String, CaseIterable, Codable {
    /// macOS의 현재 화면 모양과 자동 밝음·어두움 일정을 그대로 사용.
    case system
    case light
    case dark

    static let `default` = AppearanceMode.system

    var displayName: String {
        switch self {
        case .system: return String(localized: "System")
        case .light: return String(localized: "Light")
        case .dark: return String(localized: "Dark")
        }
    }
}

enum TaskbarDesktopScope: String, CaseIterable, Codable {
    case allDesktops
    case currentDesktop

    static let `default` = TaskbarDesktopScope.allDesktops

    var displayName: String {
        switch self {
        case .allDesktops: return String(localized: "All desktops")
        case .currentDesktop: return String(localized: "Current desktop only")
        }
    }
}

struct StoredHotKeyShortcut: Equatable, Codable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    let glyphs: String
}

enum TaskbarOverflowMode: String, CaseIterable, Codable {
    case scroll
    case menu

    static let `default` = TaskbarOverflowMode.scroll

    var displayName: String {
        switch self {
        case .scroll: return String(localized: "Horizontal scroll")
        case .menu: return String(localized: "Overflow menu")
        }
    }
}

@MainActor
final class AppSettingsStore: ObservableObject {
    static let requestedNativeDockDelayKey = Keys.nativeDockRequestedDelay
    static let delayStep: Double = 0.1
    static let finiteDelayMin: Double = 0.1
    static let finiteDelayMax: Double = 3.0
    nonisolated static let neverHideDelay: Double = -1.0
    nonisolated static let neverWakeDelay: Double = 999.0
    static let sliderIndexMax = 31
    nonisolated static let defaultNativeDockAutoHideDelay: Double = 1.0

    /// 테마 적용 전 등록용 상시 표시 기본값. 자동 숨김 복원에 쓰는 유한 지연값과 구분.
    nonisolated static let firstRunEdgeAutoHideDelay: Double = AppSettingsStore.neverHideDelay
    nonisolated static let defaultEnabledEdgeAutoHideDelay: Double = 0.1

    /// 이전 설정의 "default"는 메뉴 막대와 같은 Taskbar 로고를 계속 표시한다.
    nonisolated static let defaultStartIcon = "startMenu"
    nonisolated static let builtInStartIcons = [
        defaultStartIcon, "default", "win10", "win11", "launchpad", "grid", "apps", "apple", "menu",
    ]

    @Published private(set) var titleFontSize: Int
    @Published private(set) var taskbarTransparency: Int
    @Published private(set) var taskbarCombineMode: TaskbarCombineMode
    @Published private(set) var taskbarAlignment: TaskbarAlignment
    @Published private(set) var taskbarOverflowMode: TaskbarOverflowMode
    @Published private(set) var taskbarDesktopScope: TaskbarDesktopScope
    @Published private(set) var usesGlassBackground: Bool
    @Published private(set) var groupTasksByApp: Bool
    @Published private(set) var showsTaskTitles: Bool
    @Published private(set) var marksWindowState: Bool
    @Published private(set) var launchAtLogin: Bool
    @Published private(set) var isEnabled: Bool
    @Published private(set) var showMenuBarIcon: Bool
    @Published private(set) var showsBadges: Bool
    @Published private(set) var badgeAttentionEnabled: Bool
    @Published private(set) var theme: TaskbarTheme
    var isFirstRunThemePending: Bool { defaults.bool(forKey: Keys.firstRunThemePending) }
    @Published private(set) var startMenuScale: Int
    @Published private(set) var startMenuFontSize: Int
    @Published private(set) var startMenuColumns: Int
    @Published private(set) var startMenuPreferences: StartMenuPreferences
    @Published private(set) var startIcon: String
    @Published private(set) var startIconPNG: Data?
    @Published private(set) var showFrequentApps: Bool
    @Published private(set) var recentAppLimit: Int
    @Published private(set) var showRecentApps: Bool
    @Published private(set) var recordsAppUsage: Bool
    @Published private(set) var dockPanelHeight: DockPanelHeight
    @Published private(set) var windowLabelWidth: WindowLabelWidth
    var chipLabelSizing: ChipLabelSizing {
        ChipLabelSizing(width: windowLabelWidth)
    }
    // Combine 전달 후가 아닌 값 발행 시점에 호스트가 레이아웃 변경을 감싸 로컬 애니메이션 방지.
    var layoutChangeHandler: ((TaskbarLayoutKind, () -> Void) -> Void)?
    var themeLayoutHandler: ((() -> Void) -> Void)?
    private(set) var isApplyingThemeLayout = false
    /// 최대화 창을 작업표시줄에서 띄우는 설정. 새 설치에서는 테마 기본값과 함께 적용.
    @Published private(set) var windowLiftEnabled: Bool
    @Published private(set) var generalWindowLiftEnabled: Bool
    @Published private(set) var windowPreviewsEnabled: Bool
    @Published private(set) var windowPreviewLayout: WindowPreviewLayout
    @Published private(set) var fullscreenIntentEnabled: Bool
    /// 전면에 있는 단일 창 버튼·고정 아이콘을 다시 누를 때 최소화할지 여부. 끄면 활성화만 다시 요청.
    @Published private(set) var minimizesFrontWindowOnClick: Bool
    @Published private(set) var stripWheelSpeed: StripWheelSpeed
    @Published private(set) var pinnedAppOrderLocked: Bool
    @Published private(set) var edgeToggleShortcut: StoredHotKeyShortcut?
    @Published private(set) var startMenuShortcut: StoredHotKeyShortcut?
    /// 저장값이 없거나 알 수 없는 값이면 시스템 화면 모양 사용.
    @Published private(set) var appearanceMode: AppearanceMode
    @Published private(set) var taskbarScreenPlacement: TaskbarScreenPlacement
    @Published private(set) var displayButtonScope: TaskbarDisplayButtonScope
    @Published private(set) var hasSeenWelcome: Bool
    @Published private(set) var nativeDockAutoHideDelay: Double
    var nativeDockRequestedDelay: Double? {
        if let requested = Self.storedNumericValue(defaults.object(forKey: Keys.nativeDockRequestedDelay)) {
            return Self.snapDelay(requested) == Self.neverHideDelay ? nil : Self.neverWakeDelay
        }
        return Self.neverWakeDelay
    }
    var hidesNativeDock: Bool { nativeDockRequestedDelay != nil }
    @Published private(set) var edgeAutoHideDelay: Double
    private(set) var lastEnabledEdgeAutoHideDelay: Double
    private(set) var lastEnabledNativeDockAutoHideDelay: Double

    var nativeDockAutoHideEnabled: Bool { nativeDockAutoHideDelay != Self.neverHideDelay }
    var edgeAutoHideEnabled: Bool { edgeAutoHideDelay != Self.neverHideDelay }
    var taskbarPerDisplaySeedPending: Bool {
        defaults.bool(forKey: Keys.taskbarScreenPerDisplaySeedPending)
    }
    var hasStoredTaskbarScreenChoice: Bool {
        defaults.object(forKey: Keys.taskbarScreenMode) != nil
    }

    private let defaults: UserDefaults
    private let persistentDomainName: String?

    /// 기존 저장값을 이전·정규화하고 사용자 선택과 새 버전의 알 수 없는 모드는 보존.
    init(
        defaults: UserDefaults = .standard,
        persistentDomainName: String? = nil,
        migrationSourceDomainName: String? = nil
    ) {
        self.defaults = defaults
        let domainName =
            persistentDomainName ?? (defaults === UserDefaults.standard ? Bundle.main.bundleIdentifier : nil)
        self.persistentDomainName = domainName
        Self.migrateForkKeys(
            in: defaults,
            domainName: domainName,
            sourceDomainName: migrationSourceDomainName ?? domainName
        )
        Self.migrateLegacyEnabledKey(
            defaults: defaults,
            enabledKey: Keys.nativeDockAutoHideEnabled,
            delayKey: Keys.nativeDockAutoHideDelay
        )
        Self.migrateLegacyEnabledKey(
            defaults: defaults,
            enabledKey: Keys.edgeAutoHideEnabled,
            delayKey: Keys.edgeAutoHideDelay
        )
        defaults.register(defaults: [
            Keys.usesGlassBackground: true,
            Keys.showsTaskTitles: true,
            Keys.marksWindowState: true,
            Keys.launchAtLogin: false,
            Keys.isEnabled: true,
            Keys.showMenuBarIcon: true,
            Keys.showsBadges: true,
            Keys.showRecentApps: true,
            Keys.recordsAppUsage: true,
            Keys.fullscreenIntentEnabled: true,
            Keys.minimizesFrontWindowOnClick: true,
            Keys.nativeDockAutoHideDelay: Self.defaultNativeDockAutoHideDelay,
            // 등록 기본값은 상시 표시. 자동 숨김 복원용 초기값은 별도의 유한 지연값 사용.
            Keys.edgeAutoHideDelay: Self.firstRunEdgeAutoHideDelay,
        ])

        titleFontSize = Self.storedInteger(defaults, Keys.titleFontSize, range: 10...16, fallback: 12)
        taskbarTransparency = Self.storedInteger(defaults, Keys.taskbarTransparency, range: 0...100, fallback: 50)
        taskbarCombineMode =
            TaskbarCombineMode(rawValue: defaults.string(forKey: Keys.taskbarCombineMode) ?? "") ?? .never
        // 저장된 테마가 없거나 알 수 없는 기존 설치는 Windows 11 배치 유지. 새 설치는 첫 실행에 추천 설정 적용.
        let storedTheme = TaskbarTheme(rawValue: defaults.string(forKey: Keys.startMenuStyle) ?? "") ?? .windows11
        taskbarAlignment =
            TaskbarAlignment(rawValue: defaults.string(forKey: Keys.taskbarAlignment) ?? "") ?? storedTheme.alignment
        taskbarOverflowMode =
            TaskbarOverflowMode(rawValue: defaults.string(forKey: Keys.taskbarOverflowMode) ?? "") ?? .default
        taskbarDesktopScope =
            TaskbarDesktopScope(rawValue: defaults.string(forKey: Keys.taskbarDesktopScope) ?? "") ?? .default
        usesGlassBackground = defaults.bool(forKey: Keys.usesGlassBackground)
        groupTasksByApp = defaults.bool(forKey: Keys.groupTasksByApp)
        showsTaskTitles = defaults.bool(forKey: Keys.showsTaskTitles)
        marksWindowState = defaults.bool(forKey: Keys.marksWindowState)
        launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        isEnabled = defaults.bool(forKey: Keys.isEnabled)
        showMenuBarIcon = defaults.bool(forKey: Keys.showMenuBarIcon)
        showsBadges = defaults.bool(forKey: Keys.showsBadges)
        badgeAttentionEnabled = defaults.bool(forKey: Keys.badgeAttentionEnabled)
        theme = storedTheme
        startMenuScale = Self.storedInteger(defaults, Keys.startMenuScale, range: 70...150, fallback: 100)
        startMenuFontSize = Self.storedInteger(defaults, Keys.startMenuFontSize, range: 10...18, fallback: 13)
        startMenuColumns = Self.storedInteger(defaults, Keys.startMenuColumns, range: 3...6, fallback: 5)
        startMenuPreferences =
            defaults.data(forKey: Keys.startMenuPreferences).flatMap {
                try? JSONDecoder().decode(StartMenuPreferences.self, from: $0)
            }?.sanitized() ?? StartMenuPreferences()
        startIcon = defaults.string(forKey: Keys.startIcon) ?? Self.defaultStartIcon
        startIconPNG = defaults.data(forKey: Keys.startIconPNG)
        let storedFrequentApps = defaults.object(forKey: Keys.showFrequentApps) as? Bool
        let initialFrequentApps =
            storedFrequentApps
            ?? (storedTheme == .windows10 && defaults.bool(forKey: Keys.showRecentApps))
        showFrequentApps = initialFrequentApps
        if storedFrequentApps == nil { defaults.set(initialFrequentApps, forKey: Keys.showFrequentApps) }
        recentAppLimit = Self.storedInteger(defaults, Keys.recentAppLimit, range: 1...10, fallback: 5)
        showRecentApps = defaults.bool(forKey: Keys.showRecentApps)
        recordsAppUsage = defaults.bool(forKey: Keys.recordsAppUsage)
        // 기존 사용자의 창 크기는 명시적 선택 없이 변경하지 않음.
        // 새 설치에서는 prepareThemeForFreshInstall이 명시적으로 설정.
        windowLiftEnabled = defaults.bool(forKey: Keys.windowLiftEnabled)
        generalWindowLiftEnabled = defaults.bool(forKey: Keys.generalWindowLiftEnabled)
        windowPreviewsEnabled = defaults.bool(forKey: Keys.windowPreviewsEnabled)
        windowPreviewLayout =
            WindowPreviewLayout(rawValue: defaults.string(forKey: Keys.windowPreviewLayout) ?? "") ?? .horizontal
        // 등록 기본값 없이, 키가 없으면 아직 안내를 보지 않은 상태.
        hasSeenWelcome = defaults.bool(forKey: Keys.hasSeenWelcome)
        fullscreenIntentEnabled = defaults.bool(forKey: Keys.fullscreenIntentEnabled)
        minimizesFrontWindowOnClick = defaults.bool(forKey: Keys.minimizesFrontWindowOnClick)
        stripWheelSpeed = StripWheelSpeed(rawValue: defaults.string(forKey: Keys.stripWheelSpeed) ?? "") ?? .normal
        pinnedAppOrderLocked = defaults.bool(forKey: Keys.pinnedAppOrderLocked)
        edgeToggleShortcut = Self.storedHotKeyShortcut(defaults.dictionary(forKey: Keys.edgeToggleShortcut))
        startMenuShortcut = Self.storedHotKeyShortcut(defaults.dictionary(forKey: Keys.startMenuShortcut))
        // 키가 없다는 의미를 시스템 따르기로 유지하도록 초기화 시 화면 모양을 다시 저장하지 않음.
        appearanceMode = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .default
        let pinnedSelection = Self.storedPinnedScreenSelection(
            defaults.dictionary(forKey: Keys.taskbarScreenPinned)
        )
        let savedScope = defaults.string(forKey: Keys.displayButtonScope)
        displayButtonScope = TaskbarDisplayButtonScope(rawValue: savedScope ?? "") ?? .allDisplays
        switch defaults.string(forKey: Keys.taskbarScreenMode) {
        case nil, TaskbarScreenMode.followMouse.rawValue:
            taskbarScreenPlacement = .followMouse
        case TaskbarScreenMode.mainDisplay.rawValue:
            taskbarScreenPlacement = .mainDisplay
        case TaskbarScreenMode.allScreens.rawValue:
            taskbarScreenPlacement = .allScreens
        case TaskbarScreenMode.allScreensPerDisplay.rawValue:
            taskbarScreenPlacement = .allScreens
            if savedScope == nil {
                displayButtonScope = .owningDisplay
                defaults.set(
                    TaskbarDisplayButtonScope.owningDisplay.rawValue,
                    forKey: Keys.displayButtonScope
                )
            }
            defaults.set(TaskbarScreenMode.allScreens.rawValue, forKey: Keys.taskbarScreenMode)
        case TaskbarScreenMode.pinned.rawValue:
            if let pinnedSelection {
                taskbarScreenPlacement = .pinned(pinnedSelection)
            } else {
                taskbarScreenPlacement = .followMouse
                defaults.set(TaskbarScreenMode.followMouse.rawValue, forKey: Keys.taskbarScreenMode)
            }
        default:
            // 이후 버전에서 추가한 모드는 디스크 값을 보존.
            taskbarScreenPlacement = .followMouse
        }
        // 새 높이 키를 우선 사용하고 없으면 이전 dockSize 단계에서 이전. 되돌리기를 위해 이전 키는 보존.
        dockPanelHeight = Self.storedDockPanelHeight(defaults: defaults)
        windowLabelWidth = WindowLabelWidth(
            clamping: CGFloat(
                DefaultsValueParsing.finiteNumericValue(defaults.object(forKey: Keys.windowLabelWidth))
                    ?? Double(WindowLabelWidth.default.points)
            )
        )
        let nativeDelay = Self.sanitizedStoredDelay(
            defaults.object(forKey: Keys.nativeDockAutoHideDelay),
            fallback: Self.defaultNativeDockAutoHideDelay
        )
        nativeDockAutoHideDelay = nativeDelay
        if nativeDelay == Self.neverHideDelay {
            lastEnabledNativeDockAutoHideDelay = Self.sanitizedLastEnabledDelay(
                Self.storedNumericValue(defaults.object(forKey: Keys.nativeDockAutoHideLastEnabledDelay)),
                fallback: Self.defaultNativeDockAutoHideDelay
            )
        } else {
            lastEnabledNativeDockAutoHideDelay = nativeDelay
        }
        let edgeDelay = Self.sanitizedStoredDelay(
            defaults.object(forKey: Keys.edgeAutoHideDelay),
            fallback: Self.defaultEnabledEdgeAutoHideDelay
        )
        edgeAutoHideDelay = edgeDelay
        if edgeDelay == Self.neverHideDelay {
            lastEnabledEdgeAutoHideDelay = Self.sanitizedLastEnabledDelay(
                Self.storedNumericValue(defaults.object(forKey: Keys.edgeAutoHideLastEnabledDelay)),
                fallback: Self.defaultEnabledEdgeAutoHideDelay
            )
        } else {
            lastEnabledEdgeAutoHideDelay = edgeDelay
        }
        defaults.set(Double(dockPanelHeight.points), forKey: Keys.dockPanelHeight)
        defaults.set(nativeDelay, forKey: Keys.nativeDockAutoHideDelay)
        defaults.set(lastEnabledNativeDockAutoHideDelay, forKey: Keys.nativeDockAutoHideLastEnabledDelay)
        defaults.set(edgeDelay, forKey: Keys.edgeAutoHideDelay)
        defaults.set(lastEnabledEdgeAutoHideDelay, forKey: Keys.edgeAutoHideLastEnabledDelay)
    }

    /// 값 발행과 저장을 같은 레이아웃 트랜잭션에서 수행해 패널과 카드 높이를 함께 변경.
    func setDockPanelHeight(_ value: DockPanelHeight) {
        guard dockPanelHeight != value else { return }
        changeLayout(.height) {
            dockPanelHeight = value
            defaults.set(Double(value.points), forKey: Keys.dockPanelHeight)
        }
    }

    /// 너비 발행과 저장을 애니메이션 없는 레이아웃 변경으로 묶어 표시 불일치 방지.
    func setWindowLabelWidth(_ value: WindowLabelWidth) {
        guard windowLabelWidth != value else { return }
        changeLayout(.labelWidth) {
            windowLabelWidth = value
            defaults.set(Double(value.points), forKey: Keys.windowLabelWidth)
        }
    }

    /// 호스트의 레이아웃 조정과 Published 변경을 애니메이션 없는 트랜잭션에서 함께 실행.
    private func changeLayout(_ kind: TaskbarLayoutKind, mutation: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            if !isApplyingThemeLayout, let layoutChangeHandler {
                layoutChangeHandler(kind, mutation)
            } else {
                mutation()
            }
        }
    }

    /// 운영체제에 단축키를 등록한 후 성공한 조합만 저장.
    func setEdgeToggleShortcut(_ value: StoredHotKeyShortcut?) {
        guard edgeToggleShortcut != value else { return }
        edgeToggleShortcut = value
        guard let value else {
            defaults.removeObject(forKey: Keys.edgeToggleShortcut)
            return
        }
        defaults.set(
            [
                "keyCode": Int(value.keyCode),
                "modifiers": Int(value.carbonModifiers),
                "glyphs": value.glyphs,
            ],
            forKey: Keys.edgeToggleShortcut
        )
    }

    /// 기본 단축키는 등록하지 않으며 해제할 때 저장 키도 제거.
    func setStartMenuShortcut(_ value: StoredHotKeyShortcut?) {
        guard startMenuShortcut != value else { return }
        startMenuShortcut = value
        guard let value else {
            defaults.removeObject(forKey: Keys.startMenuShortcut)
            return
        }
        defaults.set(
            [
                "keyCode": Int(value.keyCode),
                "modifiers": Int(value.carbonModifiers),
                "glyphs": value.glyphs,
            ],
            forKey: Keys.startMenuShortcut
        )
    }

    /// 유한 숫자만 읽어 반올림한 뒤 지원 범위로 제한. 잘못된 타입은 기본값 사용.
    private static func storedInteger(
        _ defaults: UserDefaults,
        _ key: String,
        range: ClosedRange<Int>,
        fallback: Int
    ) -> Int {
        guard let value = DefaultsValueParsing.finiteNumericValue(defaults.object(forKey: key)) else { return fallback }
        return Int(min(max(value.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    }

    func setStartMenuScale(_ value: Int) {
        let clamped = min(max(value, 70), 150)
        guard startMenuScale != clamped else { return }
        startMenuScale = clamped
        defaults.set(clamped, forKey: Keys.startMenuScale)
    }

    func setStartMenuFontSize(_ value: Int) {
        let clamped = min(max(value, 10), 18)
        guard startMenuFontSize != clamped else { return }
        startMenuFontSize = clamped
        defaults.set(clamped, forKey: Keys.startMenuFontSize)
    }

    func setStartMenuColumns(_ value: Int) {
        let clamped = min(max(value, 3), 6)
        guard startMenuColumns != clamped else { return }
        startMenuColumns = clamped
        defaults.set(clamped, forKey: Keys.startMenuColumns)
    }

    func setStartMenuPreferences(_ value: StartMenuPreferences) {
        let value = value.sanitized()
        guard value != startMenuPreferences, let data = try? JSONEncoder().encode(value) else { return }
        startMenuPreferences = value
        defaults.set(data, forKey: Keys.startMenuPreferences)
    }

    func setStartIcon(_ value: String, png: Data? = nil) {
        if let png {
            startIconPNG = png
            defaults.set(png, forKey: Keys.startIconPNG)
        }
        startIcon = value
        defaults.set(value, forKey: Keys.startIcon)
    }

    func setShowFrequentApps(_ value: Bool) {
        guard showFrequentApps != value else { return }
        showFrequentApps = value
        defaults.set(value, forKey: Keys.showFrequentApps)
    }

    func setRecentAppLimit(_ value: Int) {
        let clamped = min(max(value, 1), 10)
        guard recentAppLimit != clamped else { return }
        recentAppLimit = clamped
        defaults.set(clamped, forKey: Keys.recentAppLimit)
    }

    func setShowRecentApps(_ value: Bool) {
        guard showRecentApps != value else { return }
        showRecentApps = value
        defaults.set(value, forKey: Keys.showRecentApps)
    }

    func setRecordsAppUsage(_ value: Bool) {
        guard recordsAppUsage != value else { return }
        recordsAppUsage = value
        defaults.set(value, forKey: Keys.recordsAppUsage)
    }

    func setTitleFontSize(_ value: Int) {
        let clamped = min(max(value, 10), 16)
        guard titleFontSize != clamped else { return }
        titleFontSize = clamped
        defaults.set(clamped, forKey: Keys.titleFontSize)
    }

    func setTaskbarTransparency(_ value: Int) {
        let clamped = min(max(value, 0), 100)
        guard taskbarTransparency != clamped else { return }
        taskbarTransparency = clamped
        defaults.set(clamped, forKey: Keys.taskbarTransparency)
    }

    func setTaskbarCombineMode(_ value: TaskbarCombineMode) {
        guard taskbarCombineMode != value else { return }
        taskbarCombineMode = value
        defaults.set(value.rawValue, forKey: Keys.taskbarCombineMode)
    }

    func setTaskbarAlignment(_ value: TaskbarAlignment) {
        guard taskbarAlignment != value else { return }
        taskbarAlignment = value
        defaults.set(value.rawValue, forKey: Keys.taskbarAlignment)
    }

    func setTaskbarDesktopScope(_ value: TaskbarDesktopScope) {
        guard taskbarDesktopScope != value else { return }
        taskbarDesktopScope = value
        defaults.set(value.rawValue, forKey: Keys.taskbarDesktopScope)
    }

    func setTaskbarOverflowMode(_ value: TaskbarOverflowMode) {
        guard taskbarOverflowMode != value else { return }
        taskbarOverflowMode = value
        defaults.set(value.rawValue, forKey: Keys.taskbarOverflowMode)
    }

    func setUsesGlassBackground(_ value: Bool) {
        guard usesGlassBackground != value else { return }
        usesGlassBackground = value
        defaults.set(value, forKey: Keys.usesGlassBackground)
    }

    func setGroupTasksByApp(_ value: Bool) {
        guard groupTasksByApp != value else { return }
        groupTasksByApp = value
        defaults.set(value, forKey: Keys.groupTasksByApp)
    }

    func setShowsTaskTitles(_ value: Bool) {
        guard showsTaskTitles != value else { return }
        showsTaskTitles = value
        defaults.set(value, forKey: Keys.showsTaskTitles)
    }

    func setMarksWindowState(_ value: Bool) {
        guard marksWindowState != value else { return }
        marksWindowState = value
        defaults.set(value, forKey: Keys.marksWindowState)
    }

    func setEnabled(_ enabled: Bool) {
        guard isEnabled != enabled else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Keys.isEnabled)
    }

    func setShowMenuBarIcon(_ value: Bool) {
        guard showMenuBarIcon != value else { return }
        showMenuBarIcon = value
        defaults.set(value, forKey: Keys.showMenuBarIcon)
    }

    func setShowsBadges(_ value: Bool) {
        guard showsBadges != value else { return }
        showsBadges = value
        defaults.set(value, forKey: Keys.showsBadges)
    }

    func setBadgeAttentionEnabled(_ value: Bool) {
        guard badgeAttentionEnabled != value else { return }
        badgeAttentionEnabled = value
        defaults.set(value, forKey: Keys.badgeAttentionEnabled)
    }

    func setAppearanceMode(_ value: AppearanceMode) {
        guard appearanceMode != value else { return }
        appearanceMode = value
        defaults.set(value.rawValue, forKey: Keys.appearance)
    }

    /// 유효한 메뉴 토큰을 화면 배치로 변환. 연결이 끊긴 기존 고정 화면 선택은 유지.
    func selectTaskbarScreen(token: String, screens: [(uuid: String, title: String)]) {
        guard let selection = TaskbarScreenMenuPresentation.Selection(token: token) else { return }
        switch selection {
        case .followMouse: setTaskbarScreenPlacement(.followMouse)
        case .mainDisplay: setTaskbarScreenPlacement(.mainDisplay)
        case .allScreens:
            setDisplayButtonScope(.allDisplays)
            setTaskbarScreenPlacement(.allScreens)
        case .allScreensMainAndOwning:
            setDisplayButtonScope(.mainAndOwningDisplay)
            setTaskbarScreenPlacement(.allScreens)
        case .allScreensPerDisplay:
            setDisplayButtonScope(.owningDisplay)
            setTaskbarScreenPlacement(.allScreens)
        case .screen(let uuid):
            if let screen = screens.first(where: { $0.uuid == uuid }) {
                setTaskbarScreenPlacement(.pinned(PinnedScreenSelection(uuid: uuid, name: screen.title)))
            } else if let selection = taskbarScreenPlacement.pinnedSelection, selection.uuid == uuid {
                setTaskbarScreenPlacement(.pinned(selection))
            }
        }
    }

    func setDisplayButtonScope(_ scope: TaskbarDisplayButtonScope) {
        guard displayButtonScope != scope else { return }
        displayButtonScope = scope
        defaults.set(scope.rawValue, forKey: Keys.displayButtonScope)
    }

    /// 명시적 화면 선택은 첫 설치의 자동 배치 예약을 소비하고 고정 화면의 이름·UUID 저장.
    func setTaskbarScreenPlacement(_ value: TaskbarScreenPlacement) {
        consumeTaskbarPerDisplaySeedIfPresent()
        guard taskbarScreenPlacement != value else { return }
        taskbarScreenPlacement = value
        defaults.set(value.mode.rawValue, forKey: Keys.taskbarScreenMode)
        if let selection = value.pinnedSelection {
            defaults.set(
                ["uuid": selection.uuid, "name": selection.name],
                forKey: Keys.taskbarScreenPinned
            )
        }
    }

    func applyTaskbarPerDisplaySeed() {
        setDisplayButtonScope(.owningDisplay)
        setTaskbarScreenPlacement(.allScreens)
    }

    /// 예약 키가 저장되어 있을 때만 소비. 키가 없는 기존 사용자에게 새 이력 생성 금지.
    func consumeTaskbarPerDisplaySeedIfPresent() {
        guard defaults.object(forKey: Keys.taskbarScreenPerDisplaySeedPending) != nil,
            defaults.bool(forKey: Keys.taskbarScreenPerDisplaySeedPending)
        else { return }
        defaults.set(false, forKey: Keys.taskbarScreenPerDisplaySeedPending)
    }

    /// 저장된 UUID와 화면 이름의 타입을 확인해 손상된 고정 화면 선택 제외.
    private static func storedPinnedScreenSelection(_ dict: [String: Any]?) -> PinnedScreenSelection? {
        guard let dict,
            let uuid = dict["uuid"] as? String, !uuid.isEmpty,
            let name = dict["name"] as? String
        else { return nil }
        return PinnedScreenSelection(uuid: uuid, name: name)
    }

    /// 저장된 키 코드 범위·수정키 정수·표시 문자열을 확인해 안전하게 등록값 복원.
    private static func storedHotKeyShortcut(_ dict: [String: Any]?) -> StoredHotKeyShortcut? {
        guard let dict,
            let keyCode = dict["keyCode"] as? Int, keyCode >= 0, keyCode <= 0xFFFF,
            let rawModifiers = dict["modifiers"] as? Int, let modifiers = UInt32(exactly: rawModifiers),
            let glyphs = dict["glyphs"] as? String, !glyphs.isEmpty
        else { return nil }
        return StoredHotKeyShortcut(
            keyCode: UInt32(keyCode),
            carbonModifiers: modifiers,
            glyphs: glyphs
        )
    }

    func setWindowPreviewLayout(_ value: WindowPreviewLayout) {
        guard windowPreviewLayout != value else { return }
        windowPreviewLayout = value
        defaults.set(value.rawValue, forKey: Keys.windowPreviewLayout)
    }

    func setWindowPreviewsEnabled(_ value: Bool) {
        guard windowPreviewsEnabled != value else { return }
        windowPreviewsEnabled = value
        defaults.set(value, forKey: Keys.windowPreviewsEnabled)
    }

    func setGeneralWindowLiftEnabled(_ value: Bool) {
        guard generalWindowLiftEnabled != value else { return }
        generalWindowLiftEnabled = value
        defaults.set(value, forKey: Keys.generalWindowLiftEnabled)
    }

    func setWindowLiftEnabled(_ value: Bool) {
        guard windowLiftEnabled != value else { return }
        windowLiftEnabled = value
        defaults.set(value, forKey: Keys.windowLiftEnabled)
    }

    /// 권한 안내를 거치거나 앱을 다시 실행해도 최초 테마 선택을 마칠 수 있도록 예약한다.
    func prepareThemeForFreshInstall(lineage: InstallLineage) {
        guard lineage == .pristine else { return }
        applyThemeDefaults(.default)
        defaults.set(true, forKey: Keys.firstRunThemePending)
    }

    func finishFirstRunTheme(_ selection: TaskbarTheme?) {
        guard isFirstRunThemePending else { return }
        if let selection { applyThemeDefaults(selection) }
        defaults.removeObject(forKey: Keys.firstRunThemePending)
    }

    /// 첫 실행과 복원에서 테마 기본값을 한꺼번에 적용해 항목별 패널 재배치 방지.
    func applyThemeDefaults(_ value: TaskbarTheme) {
        let apply = {
            self.isApplyingThemeLayout = true
            defer { self.isApplyingThemeLayout = false }
            self.restorePreferences(for: value, preset: TaskbarThemePreferences(theme: value))
            self.setStartMenuPreferences(StartMenuPreferences())
        }
        if let themeLayoutHandler { themeLayoutHandler(apply) } else { apply() }
    }

    /// 구성 불러오기도 테마 적용과 같은 레이아웃 트랜잭션 사용. OS 설정과 실행 상태는 보존.
    func applyConfiguration(_ value: TaskbarConfiguration) {
        let apply = {
            self.isApplyingThemeLayout = true
            defer { self.isApplyingThemeLayout = false }
            self.restorePreferences(for: value.theme, preset: value.preferences)
            self.setStartMenuPreferences(value.startMenu)
            self.setStartIcon(value.preferences.startIcon, png: value.startIconPNG)
            // 일반 아이콘 선택과 달리 구성 교체에서는 누락된 PNG도 제거.
            if value.startIconPNG == nil {
                self.startIconPNG = nil
                self.defaults.removeObject(forKey: Keys.startIconPNG)
            }
            self.setEdgeToggleShortcut(value.taskbarShortcut)
            self.setStartMenuShortcut(value.startMenuShortcut)
            self.setRecordsAppUsage(value.recordsAppUsage)
            if let language = value.language {
                self.defaults.set(language.appleLanguagesValue, forKey: "AppleLanguages")
            } else {
                self.defaults.removeObject(forKey: "AppleLanguages")
            }
        }
        if let themeLayoutHandler { themeLayoutHandler(apply) } else { apply() }
    }

    var configuredLanguage: AppLanguageOption? {
        let saved = persistentDomainName.flatMap {
            defaults.persistentDomain(forName: $0)?["AppleLanguages"] as? [String]
        }
        return saved?.first.map { AppLanguageOption.option(matching: $0) ?? .english }
    }

    private func restorePreferences(for value: TaskbarTheme, preset: TaskbarThemePreferences) {
        if theme != value { theme = value }
        defaults.set(value.rawValue, forKey: Keys.startMenuStyle)
        defaults.removeObject(forKey: Keys.firstRunThemePending)
        setDockPanelHeight(preset.height)
        setTaskbarCombineMode(preset.combine)
        setTaskbarAlignment(preset.alignment)
        setShowsTaskTitles(preset.showsTitles)
        setGroupTasksByApp(preset.groupsByApp)
        setTaskbarOverflowMode(preset.overflow)
        setStartMenuColumns(preset.columns)
        setStartIcon(preset.startIcon)
        setGeneralWindowLiftEnabled(preset.generalLift)
        setWindowPreviewsEnabled(preset.previews)
        setWindowPreviewLayout(preset.previewLayout ?? .horizontal)
        setWindowLabelWidth(preset.labelWidth)
        setTitleFontSize(preset.titleFontSize)
        setTaskbarTransparency(preset.transparency)
        setUsesGlassBackground(preset.glass)
        setTaskbarDesktopScope(preset.desktopScope)
        setTaskbarScreenPlacement(preset.placement)
        setDisplayButtonScope(preset.buttonScope)
        setAppearanceMode(preset.appearance)
        setShowMenuBarIcon(preset.menuBarIcon)
        setMarksWindowState(preset.marksWindowState)
        setShowsBadges(preset.badges)
        setBadgeAttentionEnabled(preset.badgeAttention)
        setStartMenuScale(preset.menuScale)
        setStartMenuFontSize(preset.menuFontSize)
        setRecentAppLimit(preset.recentLimit)
        setShowRecentApps(preset.recentApps)
        setShowFrequentApps(preset.frequentApps)
        setWindowLiftEnabled(preset.windowLift)
        setFullscreenIntentEnabled(preset.fullscreenIntent)
        // 이 항목이 없는 이전 구성 파일은 기존 동작인 최소화로 복원.
        setMinimizesFrontWindowOnClick(preset.frontClickMinimizes ?? true)
        setStripWheelSpeed(preset.wheelSpeed ?? .normal)
        setPinnedAppOrderLocked(preset.pinnedAppOrderLocked ?? false)
        lastEnabledEdgeAutoHideDelay = preset.lastEdgeDelay
        defaults.set(lastEnabledEdgeAutoHideDelay, forKey: Keys.edgeAutoHideLastEnabledDelay)
        setEdgeAutoHideDelay(preset.edgeDelay)

        // 읽을 수 없는 모드도 명시적 초기화 후에는 이후 버전에서 다시 적용되지 않도록 저장.
        defaults.set(taskbarCombineMode.rawValue, forKey: Keys.taskbarCombineMode)
        defaults.set(taskbarAlignment.rawValue, forKey: Keys.taskbarAlignment)
        defaults.set(taskbarOverflowMode.rawValue, forKey: Keys.taskbarOverflowMode)
        defaults.set(appearanceMode.rawValue, forKey: Keys.appearance)
        defaults.set(taskbarScreenPlacement.mode.rawValue, forKey: Keys.taskbarScreenMode)
        defaults.set(displayButtonScope.rawValue, forKey: Keys.displayButtonScope)
        defaults.set(taskbarDesktopScope.rawValue, forKey: Keys.taskbarDesktopScope)
        if edgeToggleShortcut == nil { defaults.removeObject(forKey: Keys.edgeToggleShortcut) }
        if startMenuShortcut == nil { defaults.removeObject(forKey: Keys.startMenuShortcut) }
    }

    /// 테마 선택을 마쳐도 일시적으로 읽지 못한 Dock 설정은 다음 실행에서 다시 확인한다.
    func finishWelcomeGuide(theme: TaskbarTheme?, dockGuide: WelcomeGuideDecision.Outcome, hidesDock: Bool = false) {
        finishFirstRunTheme(theme)
        finishWelcomeDockGuide(dockGuide, hidesDock: hidesDock)
    }

    func finishWelcomeDockGuide(_ dockGuide: WelcomeGuideDecision.Outcome, hidesDock: Bool = false) {
        guard dockGuide != .skipWithoutMarking else { return }
        if !hidesDock, defaults.object(forKey: Keys.nativeDockRequestedDelay) == nil {
            setNativeDockRequestedDelay(nil)
        }
        setHasSeenWelcome(true)
    }

    func setHasSeenWelcome(_ value: Bool) {
        guard hasSeenWelcome != value else { return }
        hasSeenWelcome = value
        defaults.set(value, forKey: Keys.hasSeenWelcome)
    }

    func setFullscreenIntentEnabled(_ value: Bool) {
        guard fullscreenIntentEnabled != value else { return }
        fullscreenIntentEnabled = value
        defaults.set(value, forKey: Keys.fullscreenIntentEnabled)
    }

    func setMinimizesFrontWindowOnClick(_ value: Bool) {
        guard minimizesFrontWindowOnClick != value else { return }
        minimizesFrontWindowOnClick = value
        defaults.set(value, forKey: Keys.minimizesFrontWindowOnClick)
    }

    func setPinnedAppOrderLocked(_ value: Bool) {
        guard pinnedAppOrderLocked != value else { return }
        pinnedAppOrderLocked = value
        defaults.set(value, forKey: Keys.pinnedAppOrderLocked)
    }

    func setStripWheelSpeed(_ value: StripWheelSpeed) {
        guard stripWheelSpeed != value else { return }
        stripWheelSpeed = value
        defaults.set(value.rawValue, forKey: Keys.stripWheelSpeed)
    }

    func setLaunchAtLogin(_ value: Bool) {
        guard launchAtLogin != value else { return }
        launchAtLogin = value
        defaults.set(value, forKey: Keys.launchAtLogin)
    }

    func setNativeDockRequestedDelay(_ value: Double?) {
        guard value?.isFinite != false else { return }
        objectWillChange.send()
        if let value {
            defaults.set(Self.snapDelay(value), forKey: Keys.nativeDockRequestedDelay)
            defaults.removeObject(forKey: Keys.firstRunNativeDockHidePending)
        } else {
            Self.clearNativeDockRequests(in: defaults)
        }
    }

    nonisolated static func clearNativeDockRequests(in defaults: UserDefaults) {
        defaults.set(neverHideDelay, forKey: Keys.nativeDockRequestedDelay)
        defaults.removeObject(forKey: Keys.firstRunNativeDockHidePending)
    }

    func refreshNativeDockRequestedDelay() throws {
        guard defaults.synchronize() else { throw CocoaError(.fileReadUnknown) }
        objectWillChange.send()
    }

    /// 유한한 지연값만 단계에 맞춰 저장하고 자동 숨김으로 돌아갈 마지막 활성값 보존.
    func setNativeDockAutoHideDelay(_ value: Double) {
        guard value.isFinite else { return }
        let snapped = Self.snapDelay(value, fallbackForNonFinite: Self.defaultNativeDockAutoHideDelay)
        if snapped != Self.neverHideDelay, lastEnabledNativeDockAutoHideDelay != snapped {
            lastEnabledNativeDockAutoHideDelay = snapped
            defaults.set(snapped, forKey: Keys.nativeDockAutoHideLastEnabledDelay)
        }
        guard nativeDockAutoHideDelay != snapped else { return }
        nativeDockAutoHideDelay = snapped
        defaults.set(snapped, forKey: Keys.nativeDockAutoHideDelay)
    }

    /// 단계로 정규화한 값만 발행하며 상시 표시 전환 시 마지막 자동 숨김 지연은 보존.
    func setEdgeAutoHideDelay(_ value: Double) {
        guard value.isFinite else { return }
        let snapped = Self.snapDelay(value, fallbackForNonFinite: Self.defaultEnabledEdgeAutoHideDelay)
        if snapped != Self.neverHideDelay, lastEnabledEdgeAutoHideDelay != snapped {
            lastEnabledEdgeAutoHideDelay = snapped
            defaults.set(snapped, forKey: Keys.edgeAutoHideLastEnabledDelay)
        }
        guard edgeAutoHideDelay != snapped else { return }
        edgeAutoHideDelay = snapped
        defaults.set(snapped, forKey: Keys.edgeAutoHideDelay)
    }

    /// 상시 표시와 마지막 자동 숨김 지연 사이에서 전환.
    func toggleEdgeAutoHideMode() {
        if edgeAutoHideDelay == Self.neverHideDelay {
            setEdgeAutoHideDelay(lastEnabledEdgeAutoHideDelay)
        } else {
            setEdgeAutoHideDelay(Self.neverHideDelay)
        }
    }

    /// 양 끝은 상시 표시·호출 안 함, 내부 30단계는 0.1~3초 지연으로 변환.
    static func delayFromSliderIndex(_ index: Int) -> Double {
        let clamped = min(max(index, 0), sliderIndexMax)
        switch clamped {
        case 0:
            return neverHideDelay
        case sliderIndexMax:
            return neverWakeDelay
        case sliderIndexMax - 1:
            return finiteDelayMax
        default:
            return ((finiteDelayMin + Double(clamped - 1) * delayStep) * 10).rounded() / 10
        }
    }

    /// 센티널을 양 끝 단계로 분리하고 유한 지연은 가장 가까운 0.1초 단계로 변환.
    static func sliderIndexFromDelay(_ value: Double) -> Int {
        guard value > neverHideDelay else { return 0 }
        guard value < neverWakeDelay else { return sliderIndexMax }
        let clamped = min(max(value, finiteDelayMin), finiteDelayMax)
        return Int(((clamped - finiteDelayMin) / delayStep).rounded()) + 1
    }

    /// 비유한 값은 지정 기본값으로 대체하고 센티널 또는 0.1~3초 단계로 정규화.
    static func snapDelay(
        _ value: Double,
        fallbackForNonFinite fallback: Double = AppSettingsStore.defaultEnabledEdgeAutoHideDelay
    ) -> Double {
        guard value.isFinite else { return fallback }
        if value <= neverHideDelay { return neverHideDelay }
        if value >= neverWakeDelay { return neverWakeDelay }
        let clamped = min(max(value, finiteDelayMin), finiteDelayMax)
        return delayFromSliderIndex(Int(((clamped - finiteDelayMin) / delayStep).rounded()) + 1)
    }

    static func sanitizedStoredDelay(_ value: Any?, fallback: Double) -> Double {
        guard let value = storedNumericValue(value) else { return fallback }
        return snapDelay(value, fallbackForNonFinite: fallback)
    }

    /// 복원용 지연에는 상시 표시 센티널을 저장하지 않고 기본 자동 숨김 지연 사용.
    static func sanitizedLastEnabledDelay(
        _ value: Double?,
        fallback: Double = AppSettingsStore.defaultEnabledEdgeAutoHideDelay
    ) -> Double {
        guard let value, value.isFinite else { return fallback }
        let snapped = snapDelay(value, fallbackForNonFinite: fallback)
        return snapped == neverHideDelay ? fallback : snapped
    }

    private static func storedNumericValue(_ value: Any?) -> Double? {
        DefaultsValueParsing.finiteNumericValue(value)
    }

    /// 새 숫자 높이, 기존 단계, 기본 높이 순서로 복원.
    private static func storedDockPanelHeight(defaults: UserDefaults) -> DockPanelHeight {
        if let stored = storedNumericValue(defaults.object(forKey: Keys.dockPanelHeight)) {
            return DockPanelHeight(clamping: CGFloat(stored))
        }
        if let legacy = defaults.string(forKey: Keys.dockSize),
            let migrated = DockPanelHeight.migratingLegacyTier(rawValue: legacy)
        {
            return migrated
        }
        return .default
    }

    /// 포크 자체 도메인에서 온 초기 개발 키만 옮기고 이미 저장한 새 값은 보존.
    /// 내보내기에서는 원본 도메인을 검증하고 임시 사본 안에서만 이관.
    private static func migrateForkKeys(in defaults: UserDefaults, domainName: String?, sourceDomainName: String?) {
        guard let domainName, let sourceDomainName,
            TaskbarIdentity.isAppBundleID(sourceDomainName),
            let domain = defaults.persistentDomain(forName: domainName)
        else { return }
        let keys = [
            Keys.isEnabled, Keys.startIcon, Keys.startIconPNG, Keys.startMenuPreferences,
            Keys.titleFontSize, Keys.taskbarTransparency, Keys.startMenuScale, Keys.startMenuFontSize,
            Keys.startMenuColumns, Keys.recentAppLimit, Keys.showMenuBarIcon, Keys.showsTaskTitles,
            Keys.marksWindowState, Keys.showRecentApps, Keys.recordsAppUsage, Keys.launchAtLogin,
            Keys.dockPanelHeight, Keys.windowLabelWidth, Keys.dockSize, Keys.appearance,
            Keys.windowLiftEnabled, Keys.fullscreenIntentEnabled, Keys.edgeToggleShortcut,
            Keys.taskbarScreenMode, Keys.taskbarScreenPinned, Keys.taskbarScreenPerDisplaySeedPending,
            Keys.hasSeenWelcome, Keys.nativeDockAutoHideEnabled, Keys.nativeDockAutoHideDelay,
            Keys.nativeDockAutoHideLastEnabledDelay, Keys.edgeAutoHideEnabled, Keys.edgeAutoHideDelay,
            Keys.edgeAutoHideLastEnabledDelay,
        ]
        for key in keys {
            let previous = "com.tungsten.edge." + key.dropFirst(TaskbarIdentity.releaseID.count + 1)
            guard let value = domain[previous] else { continue }
            let destination: String
            switch key {
            case Keys.edgeAutoHideEnabled: destination = Keys.edgeAutoHideDelay
            case Keys.nativeDockAutoHideEnabled: destination = Keys.nativeDockAutoHideDelay
            default: destination = key
            }
            if domain[key] == nil && domain[destination] == nil {
                defaults.set(value, forKey: key)
            }
            defaults.removeObject(forKey: previous)
        }
    }

    /// 이전 꺼짐 값을 상시 표시 센티널로 이전한 뒤 별도 enabled 키 제거.
    private static func migrateLegacyEnabledKey(defaults: UserDefaults, enabledKey: String, delayKey: String) {
        if let storedEnabled = defaults.object(forKey: enabledKey) as? Bool, storedEnabled == false {
            defaults.set(neverHideDelay, forKey: delayKey)
        }
        defaults.removeObject(forKey: enabledKey)
    }
}

private enum Keys {
    static let firstRunThemePending = "io.github.kimchanhyung98.taskbar.firstRunThemePending"
    static let firstRunNativeDockHidePending =
        "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.firstRunHidePending"
    static let titleFontSize = "io.github.kimchanhyung98.taskbar.titleFontSize"
    static let taskbarTransparency = "io.github.kimchanhyung98.taskbar.taskbarTransparency"
    static let taskbarCombineMode = "io.github.kimchanhyung98.taskbar.taskbarCombineMode"
    static let taskbarAlignment = "io.github.kimchanhyung98.taskbar.taskbarAlignment"
    static let taskbarDesktopScope = "io.github.kimchanhyung98.taskbar.taskbarDesktopScope"
    static let taskbarOverflowMode = "io.github.kimchanhyung98.taskbar.taskbarOverflowMode"
    static let usesGlassBackground = "io.github.kimchanhyung98.taskbar.usesGlassBackground"
    static let groupTasksByApp = "io.github.kimchanhyung98.taskbar.groupTasksByApp"
    static let showsTaskTitles = "io.github.kimchanhyung98.taskbar.showsTaskTitles"
    static let marksWindowState = "io.github.kimchanhyung98.taskbar.marksWindowState"

    static let startIcon = "io.github.kimchanhyung98.taskbar.startIcon"
    static let startIconPNG = "io.github.kimchanhyung98.taskbar.startIconPNG"
    static let startMenuStyle = "io.github.kimchanhyung98.taskbar.startMenuStyle"
    static let startMenuScale = "io.github.kimchanhyung98.taskbar.startMenuScale"
    static let startMenuFontSize = "io.github.kimchanhyung98.taskbar.startMenuFontSize"
    static let startMenuColumns = "io.github.kimchanhyung98.taskbar.startMenuColumns"
    static let startMenuPreferences = "io.github.kimchanhyung98.taskbar.startMenuPreferences"
    static let showFrequentApps = "io.github.kimchanhyung98.taskbar.showFrequentApps"
    static let recentAppLimit = "io.github.kimchanhyung98.taskbar.recentAppLimit"
    static let showRecentApps = "io.github.kimchanhyung98.taskbar.showRecentApps"
    static let recordsAppUsage = "io.github.kimchanhyung98.taskbar.recordsAppUsage"
    static let launchAtLogin = "io.github.kimchanhyung98.taskbar.launchAtLogin"
    static let isEnabled = "io.github.kimchanhyung98.taskbar.isEnabled"
    static let showMenuBarIcon = "io.github.kimchanhyung98.taskbar.showMenuBarIcon"
    /// 드래그로 높이를 조절하는 버전부터 작업표시줄 높이를 포인트 단위의 연속값으로 저장.
    static let dockPanelHeight = "io.github.kimchanhyung98.taskbar.dockPanelHeight"
    static let windowLabelWidth = "io.github.kimchanhyung98.taskbar.windowLabelWidth.points"
    /// 이전 버전의 4단계 크기 문자열. 높이 설정을 이전할 때 한 번만 읽고 수정하거나 삭제하지 않음.
    static let dockSize = "io.github.kimchanhyung98.taskbar.dockSize"
    /// system, light, dark 중 하나를 저장. 키가 없으면 system 사용.
    /// 유리 효과 도입 전의 `io.github.kimchanhyung98.taskbar.appearanceMode` 키는 읽거나 수정하거나 삭제하지 않음.
    /// 이전 디자인에서 선택한 모양은 새 설정으로 가져오지 않음.
    static let appearance = "io.github.kimchanhyung98.taskbar.appearance"
    static let windowLiftEnabled = "io.github.kimchanhyung98.taskbar.windowLiftEnabled"
    static let windowPreviewLayout = "io.github.kimchanhyung98.taskbar.windowPreviewLayout"
    static let windowPreviewsEnabled = "io.github.kimchanhyung98.taskbar.windowPreviewsEnabled"
    static let generalWindowLiftEnabled = "io.github.kimchanhyung98.taskbar.generalWindowLiftEnabled"
    static let fullscreenIntentEnabled = "io.github.kimchanhyung98.taskbar.fullscreenIntentEnabled"
    static let pinnedAppOrderLocked = "io.github.kimchanhyung98.taskbar.pinnedAppOrderLocked"
    static let minimizesFrontWindowOnClick = "io.github.kimchanhyung98.taskbar.minimizesFrontWindowOnClick"
    /// slow, normal, fast 중 하나를 저장. 누락·알 수 없는 값은 normal 사용.
    static let stripWheelSpeed = "io.github.kimchanhyung98.taskbar.stripWheelSpeed"
    /// 사용자 단축키 사전: keyCode / modifiers / glyphs. 키가 없으면 기본 ⌥⇧⌘D 사용.
    static let edgeToggleShortcut = "io.github.kimchanhyung98.taskbar.hotKey.edgeAutoHideMode"
    static let startMenuShortcut = "io.github.kimchanhyung98.taskbar.hotKey.startMenu"
    /// 작업표시줄 배치. 이전 displayMode 키는 읽지 않으며, 누락은 followMouse로 처리.
    static let taskbarScreenMode = "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"
    static let displayButtonScope = "io.github.kimchanhyung98.taskbar.taskbarScreen.buttonScope"
    static let showsBadges = "io.github.kimchanhyung98.taskbar.showsBadges"
    static let badgeAttentionEnabled = "io.github.kimchanhyung98.taskbar.badgeAttentionEnabled"
    /// 고정 화면 사전: uuid / name. 포인터 따라가기로 바꿔도 마지막 고정 화면 유지.
    static let taskbarScreenPinned = "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned"
    /// 이전 버전에서 남긴 다중 화면 초기 배치 예약.
    /// 현재 새 설치에서는 생성하지 않음.
    /// true인 예약을 소비하면 false로 저장하며, 키가 없으면 예약 없음.
    static let taskbarScreenPerDisplaySeedPending =
        "io.github.kimchanhyung98.taskbar.taskbarScreen.perDisplaySeedPending"
    /// 저장 키가 바뀌면 기존 사용자에게 안내가 다시 표시되므로 유지.
    static let hasSeenWelcome = "io.github.kimchanhyung98.taskbar.hasSeenWelcome"
    static let nativeDockAutoHideEnabled = "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.enabled"
    static let nativeDockRequestedDelay = "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.requestedDelay"
    static let nativeDockAutoHideDelay = "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay"
    static let nativeDockAutoHideLastEnabledDelay =
        "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.lastEnabledDelay"
    static let edgeAutoHideEnabled = "io.github.kimchanhyung98.taskbar.autoHide.edge.enabled"
    static let edgeAutoHideDelay = "io.github.kimchanhyung98.taskbar.autoHide.edge.delay"
    static let edgeAutoHideLastEnabledDelay = "io.github.kimchanhyung98.taskbar.autoHide.edge.lastEnabledDelay"
}
