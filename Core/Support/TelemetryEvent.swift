import Foundation

/// 원문 오류·앱·창 식별자 없이 공유할 수 있는 중요 사건만 허용.
enum TelemetryDiagnostic: String, Codable, CaseIterable, Sendable {
    case phantomHealed = "phantom_healed"
    case appUnreadable = "app_unreadable"
    case fullscreenFlapping = "fullscreen_flapping"
    case windowLiftDidNotApply = "window_lift_did_not_apply"
    case windowLiftReverted = "window_lift_reverted"
    case permissionLost = "permission_lost"
    case permissionRestored = "permission_restored"
    case permissionRelaunchFailed = "permission_relaunch_failed"
    case nativeDockApplyFailed = "native_dock_apply_failed"
    case nativeDockSessionStartFailed = "native_dock_session_start_failed"
    case nativeDockRestoreFailed = "native_dock_restore_failed"
    case hotKeyRegistrationFailed = "hotkey_registration_failed"
    case loginSettingFailed = "login_setting_failed"

    var result: String {
        switch self {
        case .phantomHealed, .permissionRestored: return "recovered"
        case .windowLiftReverted: return "interrupted"
        default: return "failure"
        }
    }
}

/// 동의한 기록기가 구독할 때만 사건 전달. 큐에 대기한 이전 동의의 콜백은 토큰으로 구분.
enum TaskbarDiagnostics {
    private static let lock = NSLock()
    private static var observer: (id: UUID, handler: @Sendable (TelemetryDiagnostic, UUID) -> Void)?

    static func observe(_ handler: @escaping @Sendable (TelemetryDiagnostic, UUID) -> Void) -> UUID {
        lock.lock()
        defer { lock.unlock() }
        let id = UUID()
        observer = (id, handler)
        return id
    }

    static func removeObserver(_ id: UUID) {
        lock.lock()
        defer { lock.unlock() }
        if observer?.id == id { observer = nil }
    }

    static func isCurrent(_ id: UUID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return observer?.id == id
    }

    /// 구독이 없으면 버퍼·파일·집계를 만들지 않고 즉시 종료.
    static func record(_ event: TelemetryDiagnostic) {
        lock.lock()
        let current = observer
        lock.unlock()
        if let current { current.handler(event, current.id) }
    }
}

/// 일일 설정 요약. 표시 대상 앱·화면 신원·검색어·단축키 내용은 포함하지 않음.
struct TelemetrySettingsSnapshot: Codable, Equatable, Sendable {
    var autoHide: Bool
    var windowLift: Bool
    var generalWindowLift: Bool
    var groupTasksByApp: Bool
    var desktopScope: String
    var screenMode: String
    var startMenuStyle: String

    /// 저장 데이터가 바뀌어도 정의된 설정값만 전송 경계를 통과.
    var properties: [String: Any] {
        [
            "auto_hide": autoHide,
            "window_lift": windowLift,
            "general_window_lift": generalWindowLift,
            "group_tasks_by_app": groupTasksByApp,
            "desktop_scope": Self.allowed(desktopScope, ["allDesktops", "currentDesktop"]),
            "screen_mode": Self.allowed(
                screenMode,
                ["followMouse", "mainDisplay", "pinned", "allScreens", "allScreensPerDisplay"]
            ),
            "start_menu_style": Self.allowed(startMenuStyle, ["recommended", "windows10", "windows11"]),
        ]
    }

    private static func allowed(_ value: String, _ options: [String]) -> String {
        options.contains(value) ? value : "unknown"
    }
}

/// 허용된 요약만 저장·전송하는 단위. 재시도에서도 id와 발생 시각 유지.
struct TelemetryEvent: Codable, Equatable, Sendable {
    enum Kind: String, Codable, Sendable {
        case dailyActive = "taskbar_daily_active"
        case diagnostic = "taskbar_diagnostic"
        case diagnosticDaily = "taskbar_diagnostic_daily"
    }

    let id: UUID
    let timestamp: Date
    let distinctID: String
    let kind: Kind
    let appVersion: String
    let osMajorVersion: Int
    let buildChannel: String
    let day: String
    let diagnostic: TelemetryDiagnostic?
    let count: Int
    let settings: TelemetrySettingsSnapshot?

    /// 앱별 식별자 접두어와 유한한 횟수·이벤트별 필드 조합 확인.
    var isValid: Bool {
        guard distinctID.hasPrefix("taskbar:"), UUID(uuidString: String(distinctID.dropFirst(8))) != nil,
            timestamp.timeIntervalSince1970.isFinite, osMajorVersion > 0, osMajorVersion < 1000,
            day.range(of: #"^\d{4}-\d{2}-\d{2}$"#, options: .regularExpression) != nil,
            (1...1_000_000).contains(count)
        else { return false }
        switch kind {
        case .dailyActive: return diagnostic == nil && settings != nil && count == 1
        case .diagnostic: return diagnostic != nil && settings == nil && count == 1
        case .diagnosticDaily: return diagnostic != nil && settings == nil
        }
    }

    /// 공용 PostHog 프로젝트에서도 앱·이벤트·설치 식별자로 Taskbar 데이터를 분리.
    var payload: [String: Any] {
        var properties: [String: Any] = [
            "app": "taskbar",
            "schema_version": 1,
            "app_version": Self.safeVersion(appVersion),
            "os_major_version": osMajorVersion,
            "build_channel": ["development", "beta", "stable"].contains(buildChannel) ? buildChannel : "unknown",
            "day": day,
            "$geoip_disable": true,
        ]
        if let diagnostic {
            properties["diagnostic"] = diagnostic.rawValue
            properties["result"] = diagnostic.result
            properties["count"] = count
        }
        if let settings { properties.merge(settings.properties) { current, _ in current } }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return [
            "uuid": id.uuidString,
            "event": kind.rawValue,
            "distinct_id": distinctID,
            "timestamp": formatter.string(from: timestamp),
            "options": ["process_person_profile": false],
            "properties": properties,
        ]
    }

    private static func safeVersion(_ value: String) -> String {
        guard value.count <= 48,
            value.range(of: #"^[0-9]+(?:\.[0-9]+)*(?:[-+][A-Za-z0-9.-]+)?$"#, options: .regularExpression) != nil
        else { return "unknown" }
        return value
    }
}
