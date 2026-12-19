import AppKit
import ImageIO

/// 설정을 불러올 때 발생하는 이전·정규화 쓰기를 사본 안에만 보관한다.
/// 원본 도메인과 등록 기본값을 구분해야 언어 선택과 이전 버전 키를 정확히 읽을 수 있다.
final class ConfigurationSnapshotDefaults: UserDefaults {
    private let domain: String
    private var values: [String: Any]

    init?(suiteName: String, values: [String: Any]) {
        domain = suiteName
        self.values = values
        super.init(suiteName: suiteName)
    }

    override func object(forKey key: String) -> Any? {
        values[key] ?? super.object(forKey: key)
    }

    override func set(_ value: Any?, forKey key: String) {
        values[key] = value
    }

    override func removeObject(forKey key: String) {
        values.removeValue(forKey: key)
    }

    override func persistentDomain(forName name: String) -> [String: Any]? {
        name == domain ? values : nil
    }

    override func dictionaryRepresentation() -> [String: Any] {
        super.dictionaryRepresentation().merging(values) { _, current in current }
    }
}

/// 장치·권한·사용 기록을 제외한 이동 가능한 설정. 설정 창과 CLI가 같은 형식을 사용.
struct TaskbarConfiguration: Codable, Equatable {
    var version = 1
    let theme: TaskbarTheme
    let preferences: TaskbarThemePreferences
    let startMenu: StartMenuPreferences
    let taskbarShortcut: StoredHotKeyShortcut?
    let startMenuShortcut: StoredHotKeyShortcut?
    private(set) var startIconPNG: Data?
    let language: AppLanguageOption?
    let recordsAppUsage: Bool
    let pinnedStartApps: [String]
    let pinnedTaskbarApps: [String]
    static let maximumBytes = 8 * 1024 * 1024

    /// 앱 시작과 같은 순서로 이전해 시작 메뉴 즐겨찾기가 작업표시줄 고정에 섞이지 않도록 처리.
    @MainActor init(exporting snapshot: UserDefaults, persistentDomainName: String, migrationSourceDomainName: String) {
        let kept = KeptAppStore(defaults: snapshot)
        let start = DrawerStore(defaults: snapshot, readDockTiles: { nil })
        let store = AppSettingsStore(
            defaults: snapshot,
            persistentDomainName: persistentDomainName,
            migrationSourceDomainName: migrationSourceDomainName
        )
        self.init(store: store, startPins: start.bundleIDs, taskbarPins: kept.bundleIDs)
    }

    @MainActor init(store: AppSettingsStore, startPins: [String], taskbarPins: [String]) {
        theme = store.theme
        preferences = TaskbarThemePreferences(store: store)
        startMenu = store.startMenuPreferences
        taskbarShortcut = store.edgeToggleShortcut
        startMenuShortcut = store.startMenuShortcut
        startIconPNG = store.startIconPNG
        language = store.configuredLanguage
        recordsAppUsage = store.recordsAppUsage
        pinnedStartApps = startPins
        pinnedTaskbarApps = taskbarPins
    }

    static func read(from url: URL) throws -> Self {
        try decode(readData(from: url))
    }

    /// 심볼릭 링크는 허용하고 일반 파일만 제한 크기로 읽어 시작 시 대기·과다 할당 방지.
    static func readData(from url: URL) throws -> Data {
        guard url.isFileURL else { throw ConfigurationError.invalid }
        let resolved = url.resolvingSymlinksInPath()
        let info = try resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= maximumBytes else {
            throw ConfigurationError.invalid
        }
        let handle = try FileHandle(forReadingFrom: resolved)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: maximumBytes + 1) ?? Data()
        guard data.count <= maximumBytes else { throw ConfigurationError.invalid }
        return data
    }

    /// CLI와 시작 시 자동 적용의 저장 경로 공유. 런타임을 시작하기 전에만 호출.
    @MainActor func applyWhileStopped(defaults: UserDefaults = .standard, persistentDomainName: String? = nil) throws {
        let value = try validate()
        let store = AppSettingsStore(defaults: defaults, persistentDomainName: persistentDomainName)
        store.applyConfiguration(value)
        DrawerStore(defaults: defaults, readDockTiles: { nil }).replace(with: pinnedStartApps)
        KeptAppStore(defaults: defaults).replace(with: pinnedTaskbarApps)
        // 처음 가져온 Mac의 초기 구성 선택이 파일 내용을 덮어쓰지 않도록 완료 표시.
        store.setHasSeenWelcome(true)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= maximumBytes else { throw ConfigurationError.invalid }
        let value: Self
        do { value = try JSONDecoder().decode(Self.self, from: data) } catch { throw ConfigurationError.invalid }
        return try value.validate()
    }

    func encoded() throws -> Data {
        let value = try validate()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    static let maximumPins = 200

    /// 이전 목록을 그대로 내보낼 수 없으면 원래 순서를 백업하고 유효한 앱을 한도까지 복원.
    static func restoredPins(_ ids: [String], defaults: UserDefaults, key: String) -> [String] {
        let restored = Array(ids.lazy.filter(validPin).prefix(maximumPins))
        guard restored.count != ids.count else { return ids }
        let backupKey = key + ".before200Limit"
        if defaults.object(forKey: backupKey) == nil {
            defaults.set(ids, forKey: backupKey)
        }
        return restored
    }

    private static func validPin(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 255 && !id.contains(where: { $0.isWhitespace || $0.isNewline })
    }

    /// 개별 고정도 구성 파일로 내보내고 다시 읽을 수 있는 범위로 제한.
    static func canAppendPin(_ id: String, to pins: [String]) -> Bool {
        pins.count < maximumPins && validPin(id) && !pins.contains(id)
    }

    static func validPins(_ ids: [String]) -> Bool {
        ids.count <= maximumPins && Set(ids).count == ids.count && ids.allSatisfy(validPin)
    }

    /// 부분 적용을 막도록 전체 값을 검사하고, PNG를 축소한 구성 반환.
    @discardableResult
    func validate() throws -> Self {
        guard version == 1 else { throw ConfigurationError.unsupportedVersion }
        let p = preferences
        guard p.height == DockPanelHeight(clamping: p.height.points),
            p.labelWidth == WindowLabelWidth(clamping: p.labelWidth.points),
            (3...6).contains(p.columns), (10...16).contains(p.titleFontSize),
            (0...100).contains(p.transparency), (70...150).contains(p.menuScale),
            (10...18).contains(p.menuFontSize), (1...10).contains(p.recentLimit),
            startMenu == startMenu.sanitized(),
            Self.validDelay(p.edgeDelay, allowsVisible: true), Self.validDelay(p.lastEdgeDelay, allowsVisible: false),
            p.startIcon == "png" || AppSettingsStore.builtInStartIcons.contains(p.startIcon)
        else { throw ConfigurationError.invalid }
        if let screen = p.placement.pinnedSelection {
            guard !screen.uuid.isEmpty, screen.uuid.count <= 128, !screen.name.isEmpty, screen.name.count <= 256 else {
                throw ConfigurationError.invalid
            }
        }
        guard Self.validPins(pinnedStartApps), Self.validPins(pinnedTaskbarApps) else {
            throw ConfigurationError.invalid
        }
        for key in [taskbarShortcut, startMenuShortcut].compactMap({ $0 }) {
            guard key.keyCode <= 0xFFFF, !key.glyphs.isEmpty, key.glyphs.count <= 64,
                HotKeyShortcutValidation.validate(keyCode: key.keyCode, carbonModifiers: key.carbonModifiers) == nil
            else { throw ConfigurationError.invalidShortcut }
        }
        let edge = taskbarShortcut.map(GlobalHotKeyShortcut.init(stored:)) ?? .edgeAutoHideMode
        if let start = startMenuShortcut, start.keyCode == edge.keyCode, start.carbonModifiers == edge.carbonModifiers {
            throw ConfigurationError.invalidShortcut
        }
        var value = self
        if let png = startIconPNG {
            value.startIconPNG = try StartIconPNG.normalized(png)
        } else if p.startIcon == "png" {
            throw ConfigurationError.invalid
        }
        return value
    }

    private static func validDelay(_ value: Double, allowsVisible: Bool) -> Bool {
        value.isFinite
            && ((0.1...3).contains(value) && abs(value * 10 - (value * 10).rounded()) < 0.00001 || value == 999
                || (allowsVisible && value == -1))
    }
}

/// PNG 선택·구성 파일에 같은 크기 제한 적용. 원본 전체 비트맵을 만들지 않고 축소.
enum StartIconPNG {
    static let maximumBytes = 5 * 1024 * 1024

    static func normalized(_ data: Data) throws -> Data {
        guard data.count <= maximumBytes,
            let source = CGImageSourceCreateWithData(
                data as CFData,
                [kCGImageSourceShouldCache: false] as CFDictionary
            ),
            CGImageSourceGetType(source) as String? == "public.png",
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int,
            (1...8192).contains(width), (1...8192).contains(height),
            let image = CGImageSourceCreateThumbnailAtIndex(
                source,
                0,
                [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: 256,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceShouldCacheImmediately: true,
                ] as CFDictionary
            )
        else { throw ConfigurationError.invalid }
        // 이미 제한 크기인 PNG는 재인코딩하지 않아 반복 가져오기 결과 유지.
        if width <= 256, height <= 256 { return data }
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw ConfigurationError.invalid
        }
        return png
    }
}

enum ConfigurationError: LocalizedError {
    case invalid, unsupportedVersion, invalidShortcut, appRunning
    var errorDescription: String? {
        switch self {
        case .invalid: return String(localized: "The configuration file is invalid. No settings were changed.")
        case .unsupportedVersion: return String(localized: "This configuration version is not supported.")
        case .invalidShortcut: return String(localized: "The configuration contains invalid or conflicting shortcuts.")
        case .appRunning:
            return String(localized: "Quit Taskbar before importing from the terminal, or import in Settings.")
        }
    }
}
