import Combine
import Foundation
import SwiftUI

/// App-wide appearance (settings window → General → Appearance). The bar, capsule, drawer, bubble,
/// menus, settings and guide windows all follow it; the stack popups stay dark either way.
///
/// It is applied as `NSApp.appearance` (`AppDelegate`) and nowhere else: the materials and SwiftUI's
/// `colorScheme` both derive from the window appearance, so one switch keeps text and plate together.
///
/// The raw value is persisted — renaming a case resets everyone who chose it to `system`.
enum AppearanceMode: String, CaseIterable, Codable {
    /// Whatever macOS is showing right now, including its own automatic light/dark schedule.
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
    // nonisolated：要在 snapDelay 的默认参数（nonisolated 求值上下文）里引用。
    nonisolated static let defaultNativeDockAutoHideDelay: Double = 1.0
    /// **全新安装时Taskbar自己那条的档位：常驻**（owner 2026-09-01 定，此前是 0.1 秒唤醒的自动隐藏）。
    /// 只用在 `register` 那一处。
    ///
    /// ⚠️ **和下面那个是两个常量，永远不许合并。** 这个是「首次装上是什么样」，
    /// 下面那个是「自动隐藏开着时用哪一档」——后者必须是**有限值**，被两处兜底依赖：
    /// remembered 值不许是 `-1`（否则 ⌥⇧⌘D 从常驻切走还是常驻，快捷键变空操作），
    /// `snapDelay` 的非有限兜底也不许是 `-1`（否则 NaN 会被解释成「常驻」这个哨兵）。
    nonisolated static let firstRunEdgeAutoHideDelay: Double = AppSettingsStore.neverHideDelay
    /// 自动隐藏**开着**时的默认档，也是 remembered 与非有限值的兜底。见上面那条 ⚠️。
    nonisolated static let defaultEnabledEdgeAutoHideDelay: Double = 0.1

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
    /// 任务条尺寸档位。面板几何与条内所有 chip 尺寸都由它派生。
    @Published private(set) var dockPanelHeight: DockPanelHeight
    @Published private(set) var windowLabelWidth: WindowLabelWidth
    var chipLabelSizing: ChipLabelSizing {
        ChipLabelSizing(width: windowLabelWidth)
    }
    // The host brackets publication, not a later Combine delivery, so local animations cannot start.
    var layoutChangeHandler: ((TaskbarLayoutKind, () -> Void) -> Void)?
    var themeLayoutHandler: ((() -> Void) -> Void)?
    private(set) var isApplyingThemeLayout = false
    /// 最大化窗口避让任务条（菜单「最大化窗口避开任务条」）。
    /// **全新安装播种为开，老用户维持关**（owner 2026-09-01；此前所有人默认关）——
    /// 它配的是同一轮定的「任务条默认常驻」：常驻会压住最大化窗口的底边，避让正好补上。
    /// 但这个功能会真的去改写**别人应用**的窗口尺寸，所以不能因为一次升级就替老用户打开，
    /// 새 설치에서는 테마 기본값과 함께 적용.
    @Published private(set) var windowLiftEnabled: Bool
    @Published private(set) var generalWindowLiftEnabled: Bool
    @Published private(set) var windowPreviewsEnabled: Bool
    /// 标准绿灯 / Control-Command-F 输入投递前预测隐藏任务条，默认开启。
    @Published private(set) var fullscreenIntentEnabled: Bool
    /// 自定义显隐任务条快捷键；nil = 默认 ⌥⇧⌘D。**只由 `SettingsCoordinator.applyEdgeToggleShortcut`
    /// 在注册成功后写入**——先落盘再注册失败会让存的键和实际生效的键分家。
    @Published private(set) var edgeToggleShortcut: StoredHotKeyShortcut?
    @Published private(set) var startMenuShortcut: StoredHotKeyShortcut?
    /// See `AppearanceMode`. Missing or unrecognised stored value = `system`.
    @Published private(set) var appearanceMode: AppearanceMode
    /// 任务条显示位置。默认 `.followMouse` = 现状（底边停留切屏）；`.pinned` 固定到某屏。
    @Published private(set) var taskbarScreenPlacement: TaskbarScreenPlacement
    @Published private(set) var displayButtonScope: TaskbarDisplayButtonScope
    /// 这台机器已经看过首次运行的欢迎引导（建议隐藏系统 Dock 那一屏）。
    /// 一次性显示状态，和「有没有真的去隐藏」无关——用户点了「以后再说」也算看过，
    /// 不再骚扰；想改的人走状态栏菜单里那条系统 Dock 滑杆。
    @Published private(set) var hasSeenWelcome: Bool
    @Published private(set) var nativeDockAutoHideDelay: Double
    var nativeDockRequestedDelay: Double? {
        if let requested = Self.storedNumericValue(defaults.object(forKey: Keys.nativeDockRequestedDelay)) {
            return Self.snapDelay(requested)
        }
        return defaults.bool(forKey: Keys.firstRunNativeDockHidePending) ? Self.neverWakeDelay : nil
    }
    @Published private(set) var edgeAutoHideDelay: Double
    /// 「自动隐藏」切换（菜单/全局快捷键）从常驻恢复时要回到的延迟值。
    /// 只允许有限档位（0.1...3.0）或不唤醒（999），绝不允许常驻（-1）本身。
    private(set) var lastEnabledEdgeAutoHideDelay: Double
    /// 系统 Dock 组的镜像 remembered，规则同上（回退默认档位是 1.0）。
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
        // remembered 键（lastEnabledDelay）不注册默认值：区分「从未写过」和「真实写过」，
        // 从未写过时由下面的播种逻辑决定，而不是静默拿到一个注册出来的假历史值。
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
            Keys.nativeDockAutoHideDelay: Self.defaultNativeDockAutoHideDelay,
            // 首次安装 = 常驻；remembered 的种子仍是有限档，见常量注释。
            Keys.edgeAutoHideDelay: Self.firstRunEdgeAutoHideDelay,
        ])

        titleFontSize = Self.storedInteger(defaults, Keys.titleFontSize, range: 10...16, fallback: 12)
        taskbarTransparency = Self.storedInteger(defaults, Keys.taskbarTransparency, range: 0...100, fallback: 50)
        taskbarCombineMode =
            TaskbarCombineMode(rawValue: defaults.string(forKey: Keys.taskbarCombineMode) ?? "") ?? .never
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
        startIcon = defaults.string(forKey: Keys.startIcon) ?? "default"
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
        // 有意**不**进上面的 register：缺键即 false = 老用户维持关。
        // 새 설치에서는 prepareThemeForFreshInstall이 명시적으로 설정.
        // register 一个 true 会把**所有**从没碰过这个开关的老用户一并打开，而这个功能
        // 会改写别人应用的窗口尺寸，不能靠一次升级静默生效。
        windowLiftEnabled = defaults.bool(forKey: Keys.windowLiftEnabled)
        generalWindowLiftEnabled = defaults.bool(forKey: Keys.generalWindowLiftEnabled)
        windowPreviewsEnabled = defaults.bool(forKey: Keys.windowPreviewsEnabled)
        // 등록 기본값 없이, 키가 없으면 아직 안내를 보지 않은 상태.
        hasSeenWelcome = defaults.bool(forKey: Keys.hasSeenWelcome)
        fullscreenIntentEnabled = defaults.bool(forKey: Keys.fullscreenIntentEnabled)
        // 有意不 register：缺键即 nil = 默认 ⌥⇧⌘D；坏数据（手改过、类型不对）也回落 nil。
        edgeToggleShortcut = Self.storedHotKeyShortcut(defaults.dictionary(forKey: Keys.edgeToggleShortcut))
        startMenuShortcut = Self.storedHotKeyShortcut(defaults.dictionary(forKey: Keys.startMenuShortcut))
        // Read only, never written back here: a missing key keeps meaning "follow the system".
        appearanceMode = AppearanceMode(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .default
        // 有意不 register：缺键即 followMouse = 现状行为，老用户升级无感。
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
        // Bar height: the new key wins; a user upgrading from the four-tier releases carries only
        // the legacy `dockSize` string, which is mapped once (the legacy key is read here and
        // never written or removed, so a rollback still finds it). Corrupt values fall back to
        // the native height and are rewritten immediately, like every other key here.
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

    /// Called on every accepted tick of a height drag (the drag decision already dedupes to
    /// whole points, so a tick that changes nothing never reaches the publisher or the disk).
    func setDockPanelHeight(_ value: DockPanelHeight) {
        guard dockPanelHeight != value else { return }
        changeLayout(.height) {
            dockPanelHeight = value
            defaults.set(Double(value.points), forKey: Keys.dockPanelHeight)
        }
    }

    func setWindowLabelWidth(_ value: WindowLabelWidth) {
        guard windowLabelWidth != value else { return }
        changeLayout(.labelWidth) {
            windowLabelWidth = value
            defaults.set(Double(value.points), forKey: Keys.windowLabelWidth)
        }
    }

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

    /// 只应由 `SettingsCoordinator.applyEdgeToggleShortcut` 在**注册成功后**调用（见属性注释）。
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
        // 切回 followMouse 时**保留** pinned 字典不删（remembered 惯例，
        // 同 lastEnabledEdgeAutoHideDelay 的精神：再切回固定档时还记得上次选的屏）。
    }

    func applyTaskbarPerDisplaySeed() {
        setDisplayButtonScope(.owningDisplay)
        setTaskbarScreenPlacement(.allScreens)
    }

    func consumeTaskbarPerDisplaySeedIfPresent() {
        guard defaults.object(forKey: Keys.taskbarScreenPerDisplaySeedPending) != nil,
            defaults.bool(forKey: Keys.taskbarScreenPerDisplaySeedPending)
        else { return }
        defaults.set(false, forKey: Keys.taskbarScreenPerDisplaySeedPending)
    }

    private static func storedPinnedScreenSelection(_ dict: [String: Any]?) -> PinnedScreenSelection? {
        guard let dict,
            let uuid = dict["uuid"] as? String, !uuid.isEmpty,
            let name = dict["name"] as? String
        else { return nil }
        return PinnedScreenSelection(uuid: uuid, name: name)
    }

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

    func finishWelcomeGuide(theme: TaskbarTheme?, dockGuide: WelcomeGuideDecision.Outcome, hidesDock: Bool = false) {
        finishFirstRunTheme(theme)
        if dockGuide == .present && !hidesDock {
            defaults.removeObject(forKey: Keys.firstRunNativeDockHidePending)
        }
        if dockGuide != .skipWithoutMarking { setHasSeenWelcome(true) }
    }

    func prepareNativeDockForFreshInstall(lineage: InstallLineage) {
        guard lineage == .pristine, nativeDockRequestedDelay == nil else { return }
        defaults.set(true, forKey: Keys.firstRunNativeDockHidePending)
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

    func setLaunchAtLogin(_ value: Bool) {
        guard launchAtLogin != value else { return }
        launchAtLogin = value
        defaults.set(value, forKey: Keys.launchAtLogin)
    }

    func setNativeDockRequestedDelay(_ value: Double?) {
        guard value?.isFinite != false else { return }
        if let value {
            defaults.set(Self.snapDelay(value), forKey: Keys.nativeDockRequestedDelay)
            defaults.removeObject(forKey: Keys.firstRunNativeDockHidePending)
        } else {
            Self.clearNativeDockRequests(in: defaults)
        }
    }

    nonisolated static func clearNativeDockRequests(in defaults: UserDefaults) {
        defaults.removeObject(forKey: Keys.nativeDockRequestedDelay)
        defaults.removeObject(forKey: Keys.firstRunNativeDockHidePending)
    }

    func refreshNativeDockRequestedDelay() throws {
        guard defaults.synchronize() else { throw CocoaError(.fileReadUnknown) }
    }

    func setNativeDockAutoHideDelay(_ value: Double) {
        guard value.isFinite else { return }
        let snapped = Self.snapDelay(value, fallbackForNonFinite: Self.defaultNativeDockAutoHideDelay)
        // remembered 同步先于 active 去重：active 未变时也要修正 remembered。
        if snapped != Self.neverHideDelay, lastEnabledNativeDockAutoHideDelay != snapped {
            lastEnabledNativeDockAutoHideDelay = snapped
            defaults.set(snapped, forKey: Keys.nativeDockAutoHideLastEnabledDelay)
        }
        guard nativeDockAutoHideDelay != snapped else { return }
        nativeDockAutoHideDelay = snapped
        defaults.set(snapped, forKey: Keys.nativeDockAutoHideDelay)
    }

    // 系统 Dock 组刻意不提供盲翻的 toggle 方法：系统状态可被外部改（⌥⌘D / 系统设置），
    // 盲翻本地存值会在两者脱节时翻错方向。菜单里的显隐命令已于 2026-08-01 删除，
    // 整组改由滑块 + 确认行表达，翻转这件事交还给系统自己的 ⌥⌘D。
    //
    // 因此 `lastEnabledNativeDockAutoHideDelay` 目前**没有读取方**（原先只有那条命令用它来
    // 恢复「上次的档」）：滑块自己带着位置，不需要记忆。字段与持久化保留——它是用户数据，
    // 删键属于有损迁移，且命令一旦回归就还要用。不是漏读。

    func setEdgeAutoHideDelay(_ value: Double) {
        guard value.isFinite else { return }
        let snapped = Self.snapDelay(value, fallbackForNonFinite: Self.defaultEnabledEdgeAutoHideDelay)
        // remembered 同步先于 active 去重：active 未变时也要修正 remembered。
        if snapped != Self.neverHideDelay, lastEnabledEdgeAutoHideDelay != snapped {
            lastEnabledEdgeAutoHideDelay = snapped
            defaults.set(snapped, forKey: Keys.edgeAutoHideLastEnabledDelay)
        }
        guard edgeAutoHideDelay != snapped else { return }
        edgeAutoHideDelay = snapped
        defaults.set(snapped, forKey: Keys.edgeAutoHideDelay)
    }

    /// Taskbar的「自动隐藏」切换：常驻 ⇄ 上一次的延迟（含不唤醒 999）。
    /// 命名避免 "Now"——切到自动隐藏侧不是立即隐藏，仍走原空闲计时与鼠标判定。
    func toggleEdgeAutoHideMode() {
        if edgeAutoHideDelay == Self.neverHideDelay {
            setEdgeAutoHideDelay(lastEnabledEdgeAutoHideDelay)
        } else {
            setEdgeAutoHideDelay(Self.neverHideDelay)
        }
    }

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

    static func sliderIndexFromDelay(_ value: Double) -> Int {
        guard value > neverHideDelay else { return 0 }
        guard value < neverWakeDelay else { return sliderIndexMax }
        let clamped = min(max(value, finiteDelayMin), finiteDelayMax)
        return Int(((clamped - finiteDelayMin) / delayStep).rounded()) + 1
    }

    static func snapDelay(
        _ value: Double,
        fallbackForNonFinite fallback: Double = AppSettingsStore.defaultEnabledEdgeAutoHideDelay
    ) -> Double {
        // NaN/±inf 穿透到下面的 Int(...) 转换会直接 crash（NaN 的比较全为 false，clamp 不生效）。
        guard value.isFinite else { return fallback }
        if value <= neverHideDelay { return neverHideDelay }
        if value >= neverWakeDelay { return neverWakeDelay }
        let clamped = min(max(value, finiteDelayMin), finiteDelayMax)
        return delayFromSliderIndex(Int(((clamped - finiteDelayMin) / delayStep).rounded()) + 1)
    }

    /// UserDefaults 的 active delay 读取入口。只接受真正的数值对象；字符串、布尔值和非有限值
    /// 都按该组默认档位回退，避免 `double(forKey:)` 把坏类型静默变成 0.0。
    static func sanitizedStoredDelay(_ value: Any?, fallback: Double) -> Double {
        guard let value = storedNumericValue(value) else { return fallback }
        return snapDelay(value, fallbackForNonFinite: fallback)
    }

    /// remembered 值的防御收口：缺失、类型错误、非有限、吸附后为常驻，一律回退默认档位
    /// （edge 组 0.1，系统 Dock 组 1.0）。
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
    /// Continuous bar height in points (since the drag-to-resize release).
    static let dockPanelHeight = "io.github.kimchanhyung98.taskbar.dockPanelHeight"
    static let windowLabelWidth = "io.github.kimchanhyung98.taskbar.windowLabelWidth.points"
    /// Legacy four-tier raw string. **Read once for migration, never written or removed.**
    static let dockSize = "io.github.kimchanhyung98.taskbar.dockSize"
    /// system / light / dark. Missing key = system.
    /// The pre-glass `io.github.kimchanhyung98.taskbar.appearanceMode` is an orphan and stays one: never read,
    /// written or removed — a choice made for that older look is not carried over.
    static let appearance = "io.github.kimchanhyung98.taskbar.appearance"
    static let windowLiftEnabled = "io.github.kimchanhyung98.taskbar.windowLiftEnabled"
    static let windowPreviewsEnabled = "io.github.kimchanhyung98.taskbar.windowPreviewsEnabled"
    static let generalWindowLiftEnabled = "io.github.kimchanhyung98.taskbar.generalWindowLiftEnabled"
    static let fullscreenIntentEnabled = "io.github.kimchanhyung98.taskbar.fullscreenIntentEnabled"
    /// 自定义显隐快捷键（字典：keyCode / modifiers / glyphs）。缺键 = 默认 ⌥⇧⌘D。
    static let edgeToggleShortcut = "io.github.kimchanhyung98.taskbar.hotKey.edgeAutoHideMode"
    static let startMenuShortcut = "io.github.kimchanhyung98.taskbar.hotKey.startMenu"
    /// 작업표시줄 배치. 이전 displayMode 키는 읽지 않으며, 누락은 followMouse로 처리.
    static let taskbarScreenMode = "io.github.kimchanhyung98.taskbar.taskbarScreen.mode"
    static let displayButtonScope = "io.github.kimchanhyung98.taskbar.taskbarScreen.buttonScope"
    static let showsBadges = "io.github.kimchanhyung98.taskbar.showsBadges"
    static let badgeAttentionEnabled = "io.github.kimchanhyung98.taskbar.badgeAttentionEnabled"
    /// 固定屏身份（字典：uuid / name）。切回 followMouse 时保留不删。
    static let taskbarScreenPinned = "io.github.kimchanhyung98.taskbar.taskbarScreen.pinned"
    /// A fresh install waiting to first see multiple displays. Missing key = existing user,
    /// false = already consumed.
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
