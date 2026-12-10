import AppKit
import Foundation
import Security

typealias ShellRunner = @Sendable (_ executable: String, _ arguments: [String]) throws -> Void
typealias URLOpener = @MainActor (URL) -> Bool

/// 시스템 Dock의 자동 숨김 상태. 지연값이 없으면 시스템 기본 지연을 사용.
struct NativeDockAutohideState: Equatable {
    var enabled: Bool
    var delay: Double?
}

/// 자동 숨김과 지연 설정을 함께 적용. 시스템 단축키 ⌥⌘D는 기존 지연값을 유지.
@MainActor
protocol NativeDockPreferencesServicing {
    var isAvailable: Bool { get }
    /// 외부에서 바뀐 키를 하나라도 보존했으면 true. 저널이 없거나 모두 원래대로 복원하면 false.
    func restoreAutohidePreferences() async throws -> Bool
    /// 첫 실행 안내에서 선택한 항목을 모아 Dock을 한 번만 다시 시작.
    func apply(recommendations: NativeDockRecommendations) async throws
    /// 시스템 설정이나 단축키로 바뀐 현재 상태를 조회. 읽을 수 없으면 nil 반환.
    func currentAutohideState() async -> NativeDockAutohideState?
    /// 쓰기 권한과 관계없이 시스템 설정의 Dock 페이지 열기.
    func openSystemSettings() -> Bool
    func currentMinimizePreferences() async -> DockMinimizePreferences?
    func currentPosition() async -> NativeDockPosition?
}

extension NativeDockPreferencesServicing {
    func currentMinimizePreferences() async -> DockMinimizePreferences? { nil }
    func currentPosition() async -> NativeDockPosition? { nil }
}

struct SandboxEnvironment {
    var isSandboxed: Bool

    static var current: SandboxEnvironment {
        let key = "com.apple.security.app-sandbox" as CFString
        guard let task = SecTaskCreateFromSelf(nil),
            let value = SecTaskCopyValueForEntitlement(task, key, nil)
        else {
            return SandboxEnvironment(isSandboxed: false)
        }
        return SandboxEnvironment(isSandboxed: (value as? Bool) == true)
    }
}

@MainActor
final class NativeDockPreferencesService: NativeDockPreferencesServicing {
    /// Dock에서 안정적으로 읽을 수 있는 유한 지연값.
    static let noWakeDelay = 999.0

    private let sandbox: SandboxEnvironment
    private let transaction: NativeDockTransaction
    private let autohideReader: @Sendable () -> NativeDockAutohideState?
    private let preferenceReader: @Sendable (String) throws -> Any?
    private let urlOpener: URLOpener
    private static let ioQueue = DispatchQueue(
        label: "\(TaskbarIdentity.bundleID).native-dock-io",
        qos: .userInitiated
    )

    init(
        sandbox: SandboxEnvironment = .current,
        runner: @escaping ShellRunner = { try NativeDockPreferencesService.runProcess(executable: $0, arguments: $1) },
        autohideReader: @escaping @Sendable () -> NativeDockAutohideState? = {
            NativeDockPreferencesService.readAutohideStateFromSystem()
        },
        urlOpener: @escaping URLOpener = NativeDockPreferencesService.openURL,
        defaults: UserDefaults = .standard,
        readDockValue: @escaping @Sendable (String) throws -> Any? = {
            try NativeDockPreferencesService.readDockValue($0)
        },
        restoreDockValue: @escaping @Sendable (String, Any?) throws -> Void = {
            try NativeDockPreferencesService.restoreDockValue($0, $1)
        }
    ) {
        self.preferenceReader = readDockValue
        self.sandbox = sandbox
        self.transaction = NativeDockTransaction(
            defaults: defaults,
            runner: runner,
            readDockValue: readDockValue,
            restoreDockValue: restoreDockValue
        )
        self.autohideReader = autohideReader
        self.urlOpener = urlOpener
    }

    var isAvailable: Bool { !sandbox.isSandboxed }

    /// 샌드박스에서는 조회를 생략하고 별도 직렬 큐에서 Dock 설정 읽기.
    func currentAutohideState() async -> NativeDockAutohideState? {
        guard isAvailable else { return nil }
        let autohideReader = autohideReader
        return await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                continuation.resume(returning: autohideReader())
            }
        }
    }

    /// 시스템 설정이 바뀔 수 있으므로 화면 진입 때 실제 최소화 옵션 조회.
    func currentMinimizePreferences() async -> DockMinimizePreferences? {
        guard isAvailable else { return nil }
        let read = preferenceReader
        return await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                do {
                    let effect = try read("mineffect") as? String ?? "genie"
                    let into = try read("minimize-to-application") as? Bool ?? false
                    continuation.resume(
                        returning: DockMinimizePreferences(
                            effect: DockMinimizeEffect(rawValue: effect) ?? .genie,
                            intoApplication: into
                        )
                    )
                } catch { continuation.resume(returning: nil) }
            }
        }
    }

    func currentPosition() async -> NativeDockPosition? {
        guard isAvailable else { return nil }
        let read = preferenceReader
        return await withCheckedContinuation { continuation in
            Self.ioQueue.async {
                do {
                    let rawValue = try read("orientation")
                    let position =
                        rawValue == nil ? .bottom : (rawValue as? String).flatMap(NativeDockPosition.init(rawValue:))
                    continuation.resume(returning: position)
                } catch { continuation.resume(returning: nil) }
            }
        }
    }

    /// Monterey의 Dock 설정과 Ventura 이후의 데스크탑 및 Dock 설정에 같은 링크 사용.
    func openSystemSettings() -> Bool {
        if let primary = URL(string: "x-apple.systempreferences:com.apple.preference.dock"),
            urlOpener(primary)
        {
            return true
        }
        return urlOpener(URL(fileURLWithPath: "/System/Library/PreferencePanes/Dock.prefPane"))
    }

    private static func openURL(_ url: URL) -> Bool {
        NSWorkspace.shared.open(url)
    }

    nonisolated static func readAutohideStateFromSystem() -> NativeDockAutohideState? {
        let domain = "com.apple.dock" as CFString
        // 다른 프로세스가 변경한 값은 읽기 전에 CFPreferences 캐시와 동기화.
        return readAutohideState(
            synchronize: { CFPreferencesAppSynchronize(domain) },
            valueForKey: { key in
                CFPreferencesCopyAppValue(key as CFString, domain)
            }
        )
    }

    /// 동기화 실패와 읽기 오류를 실제 시스템 쓰기 없이 검사.
    nonisolated static func readAutohideState(
        synchronize: () -> Bool,
        valueForKey: (String) -> Any?
    ) -> NativeDockAutohideState? {
        guard synchronize() else { return nil }
        return decodeAutohideState(
            autohideValue: valueForKey("autohide"),
            delayValue: valueForKey("autohide-delay")
        )
    }

    /// 자동 숨김 값이 없으면 꺼짐. 켜져 있을 때 지연값이 없으면 시스템 기본값을 사용.
    nonisolated static func decodeAutohideState(
        autohideValue: Any?,
        delayValue: Any?
    ) -> NativeDockAutohideState? {
        let enabled: Bool
        if let autohideValue {
            guard let decoded = strictBooleanValue(autohideValue) else { return nil }
            enabled = decoded
        } else {
            enabled = false
        }

        if !enabled {
            let delay = delayValue.flatMap { finiteNumericValue($0) }
            return NativeDockAutohideState(enabled: false, delay: delay)
        }

        let delay: Double?
        if let delayValue {
            guard let decoded = finiteNumericValue(delayValue) else { return nil }
            delay = decoded
        } else {
            delay = nil
        }
        return NativeDockAutohideState(enabled: enabled, delay: delay)
    }

    /// 현재 사용자의 원시 Dock 값을 읽어 타입과 키 부재 상태까지 복원용으로 보존.
    nonisolated private static func readDockValue(_ key: String) throws -> Any? {
        let domain = "com.apple.dock" as CFString
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw CocoaError(.fileReadUnknown)
        }
        return CFPreferencesCopyValue(key as CFString, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }

    /// 원래 사용자 도메인 값과 키 부재를 복원하고 저장 실패를 호출자에게 전달.
    nonisolated private static func restoreDockValue(_ key: String, _ value: Any?) throws {
        let domain = "com.apple.dock" as CFString
        CFPreferencesSetValue(
            key as CFString,
            value as CFPropertyList?,
            domain,
            kCFPreferencesCurrentUser,
            kCFPreferencesAnyHost
        )
        guard CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func apply(delay: Double) async throws {
        try await apply(
            recommendations: .init(autoHideDelay: delay, minimizeEffectScale: false, minimizeIntoAppIcon: false)
        )
    }

    func apply(recommendations: NativeDockRecommendations) async throws {
        guard isAvailable else { throw NativeDockPreferencesError.sandboxed }
        let commands = Self.commands(for: recommendations)
        try await performTransaction { try $0.apply(commands, delay: recommendations.autoHideDelay) }
    }

    func restoreAutohidePreferences() async throws -> Bool {
        let available = isAvailable
        return try await performTransaction { try $0.restoreAutohidePreferences(isAvailable: available) }
    }

    /// 저널 저장·시스템 쓰기·Dock 재시작을 한 묶음으로 실행해 다른 조회나 복원이 끼어들지 않도록 처리.
    private func performTransaction<T: Sendable>(
        _ operation: @escaping @Sendable (NativeDockTransaction) throws -> T
    ) async throws -> T {
        let transaction = transaction
        return try await withCheckedThrowingContinuation { continuation in
            Self.ioQueue.async {
                continuation.resume(with: Result { try operation(transaction) })
            }
        }
    }

    struct Command: Sendable {
        let executable: String
        let arguments: [String]
        fileprivate var ownedWrite: (String, any Sendable)?
        fileprivate var persistentKey: String?
    }

    nonisolated static let restartDockCommand = Command(executable: "/usr/bin/killall", arguments: ["Dock"])

    static func commands(for delay: Double) -> [Command] {
        commands(for: .init(autoHideDelay: delay, minimizeEffectScale: false, minimizeIntoAppIcon: false))
    }

    /// 선택한 항목만 명령으로 구성. 자동 숨김 관련 값에만 복원 소유권 표시.
    static func commands(for recommendations: NativeDockRecommendations) -> [Command] {
        guard !recommendations.isEmpty else { return [] }
        var commands: [Command] = []
        func append(
            _ key: String,
            _ type: String,
            _ literal: String,
            ownedValue: (any Sendable)? = nil,
            persists: Bool = false
        ) {
            commands.append(
                Command(
                    executable: "/usr/bin/defaults",
                    arguments: ["write", "com.apple.dock", key, type, literal],
                    ownedWrite: ownedValue.map { (key, $0) },
                    persistentKey: persists ? key : nil
                )
            )
        }
        if let delay = recommendations.autoHideDelay {
            let enabled = !(delay <= AppSettingsStore.neverHideDelay)
            append("autohide", "-bool", String(enabled), ownedValue: NSNumber(value: enabled))
            if enabled {
                let effective =
                    delay >= AppSettingsStore.neverWakeDelay
                    ? noWakeDelay
                    : AppSettingsStore.snapDelay(
                        delay,
                        fallbackForNonFinite: AppSettingsStore.defaultNativeDockAutoHideDelay
                    )
                // defaults -float은 32비트 실수를 기록한다.
                append(
                    "autohide-delay",
                    "-float",
                    String(format: "%.1f", effective),
                    ownedValue: NSNumber(value: Float(effective))
                )
            }
        }
        if let delay = recommendations.autoHideDelay, delay >= AppSettingsStore.neverWakeDelay {
            append("orientation", "-string", "bottom", ownedValue: "bottom")
            append("tilesize", "-int", "1", ownedValue: 1)
            append("magnification", "-bool", "false", ownedValue: false)
        }
        if let position = recommendations.position {
            append("orientation", "-string", position.rawValue, persists: true)
        }
        if let effect = recommendations.minimizeEffect {
            append("mineffect", "-string", effect.rawValue)
        } else if recommendations.minimizeEffectScale {
            append("mineffect", "-string", "scale")
        }
        if let into = recommendations.minimizeIntoApplication {
            append("minimize-to-application", "-bool", String(into))
        } else if recommendations.minimizeIntoAppIcon {
            append("minimize-to-application", "-bool", "true")
        }
        return commands + [restartDockCommand]
    }

    /// 명령 완료를 기다리고 비정상 종료 코드를 적용 실패로 전파.
    nonisolated private static func runProcess(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NativeDockPreferencesError.commandFailed(executable: executable, status: process.terminationStatus)
        }
    }

    nonisolated private static func strictBooleanValue(_ value: Any) -> Bool? {
        DefaultsValueParsing.strictBooleanValue(value)
    }

    nonisolated private static func finiteNumericValue(_ value: Any) -> Double? {
        DefaultsValueParsing.finiteNumericValue(value)
    }
}

/// 주입한 함수는 Sendable이며, UserDefaults의 저널 읽기·수정·쓰기는 서비스의 단일 직렬 큐에서만 실행.
private struct NativeDockTransaction: @unchecked Sendable {
    let defaults: UserDefaults
    let runner: ShellRunner
    let readDockValue: @Sendable (String) throws -> Any?
    let restoreDockValue: @Sendable (String, Any?) throws -> Void
    private static let compactDockKeys = ["orientation", "tilesize", "magnification"]

    private static let journalKey = TaskbarIdentity.releaseID + ".autoHide.nativeDock.restoreJournal"

    private struct Entry: Codable {
        var original: Data?
        var applied: Data?
        var pending: Data?
        var restoring = false
        var relinquished = false

        /// 외부 변경으로 소유권을 포기하지 않았으며 적용값 또는 진행 중 목표값과 같은지 확인.
        func owns(_ value: Data?) -> Bool {
            guard !relinquished, let value else { return false }
            return value == applied || value == pending
        }
    }

    private struct Journal: Codable {
        var entries: [String: Entry] = [:]
        var needsRestart = false
    }

    /// 복원 기록이 없으면 빈 저널 반환. 손상된 기록은 덮어쓰지 않고 오류 전파.
    private func loadJournal() throws -> Journal {
        guard let stored = defaults.object(forKey: Self.journalKey) else { return Journal() }
        guard let data = stored as? Data else { throw CocoaError(.propertyListReadCorrupt) }
        return try PropertyListDecoder().decode(Journal.self, from: data)
    }

    /// 빈 저널은 제거하고 변경 기록을 동기화한 뒤 다음 시스템 쓰기 허용.
    private func save(_ journal: Journal) throws {
        if journal.entries.isEmpty {
            defaults.removeObject(forKey: Self.journalKey)
        } else {
            defaults.set(try PropertyListEncoder().encode(journal), forKey: Self.journalKey)
        }
        guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
    }

    // 원시 plist에는 Bool/정수/실수 타입을 그대로 담고, nil은 해당 사용자 도메인에 없는 키로 기록.
    private static func encodeValue(_ value: Any?) throws -> Data? {
        try value.map { try PropertyListSerialization.data(fromPropertyList: $0, format: .binary, options: 0) }
    }

    /// 자동 숨김 쓰기 전후에 복원 저널을 저장하고 요청 묶음마다 Dock을 한 번 재시작.
    func apply(_ commands: [NativeDockPreferencesService.Command], delay: Double?) throws {
        var journal =
            delay != nil || commands.contains(where: { $0.persistentKey != nil }) ? try loadJournal() : Journal()
        let leavesCompactMode = delay.map { $0 < AppSettingsStore.neverWakeDelay } ?? false
        if leavesCompactMode {
            // 유한 지연이나 상시 표시로 바꾸면 숨김 전의 위치·크기·확대를 즉시 복원.
            _ = try restore(keys: Self.compactDockKeys, journal: &journal)
        }
        for command in commands {
            if let key = command.persistentKey, journal.entries[key] != nil {
                // 이전 숨김의 위치만 먼저 복원해 실패 전후에도 영구 선택을 되돌리지 않음.
                _ = try restore(keys: [key], journal: &journal)
                journal.entries.removeValue(forKey: key)
                try save(journal)
            }
            if let (key, target) = command.ownedWrite {
                let current = try Self.encodeValue(readDockValue(key))
                var entry = journal.entries[key] ?? Entry(original: current)
                // 외부에서 값을 바꿨으면 그 값을 새 복원 원본으로 삼아 이전 사용자 선택 보존.
                if !entry.owns(current) { entry = Entry(original: current) }
                // 쓰기 도중 종료되면 이전에 적용한 값 또는 새 목표 중 실제 남은 값만 되돌린다.
                entry.applied = entry.owns(current) ? current : nil
                entry.pending = try Self.encodeValue(target)
                entry.restoring = false
                journal.entries[key] = entry
                journal.needsRestart = true
                try save(journal)
                try runner(command.executable, command.arguments)
                entry.applied = entry.pending
                entry.pending = nil
                journal.entries[key] = entry
                try save(journal)
            } else {
                try runner(command.executable, command.arguments)
            }
        }
        if leavesCompactMode {
            for key in Self.compactDockKeys { journal.entries.removeValue(forKey: key) }
        }
        if journal.needsRestart {
            journal.needsRestart = false
            try save(journal)
        }
    }

    /// 외부에서 변경한 키가 있으면 true 반환. 복원이나 Dock 재시작 실패 시 다음 실행에서 재시도.
    func restoreAutohidePreferences(isAvailable: Bool) throws -> Bool {
        var journal = try loadJournal()
        guard !journal.entries.isEmpty else { return false }
        guard isAvailable else { throw NativeDockPreferencesError.sandboxed }
        let preservedExternalChange = try restore(
            keys: ["autohide", "autohide-delay"] + Self.compactDockKeys,
            journal: &journal
        )
        if journal.needsRestart {
            try runner(
                NativeDockPreferencesService.restartDockCommand.executable,
                NativeDockPreferencesService.restartDockCommand.arguments
            )
        }
        if preservedExternalChange {
            // 재적용 요청을 먼저 지워 저널이 사라진 직후 프로세스가 중단돼도 외부 변경을 보존.
            AppSettingsStore.clearNativeDockRequests(in: defaults)
            guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
        }
        try save(Journal())
        return preservedExternalChange
    }

    /// 앱이 적용한 값만 원본으로 복원. 이미 복원한 값과 외부에서 변경한 값은 유지.
    private func restore(keys: [String], journal: inout Journal) throws -> Bool {
        var preservedExternalChange = false
        for key in keys {
            guard var entry = journal.entries[key] else { continue }
            if entry.relinquished {
                preservedExternalChange = true
                continue
            }
            let current = try Self.encodeValue(readDockValue(key))
            // 이전 복원 시도에서 원래 값까지 썼다면 같은 키를 다시 변경하지 않음.
            if current == entry.original && (entry.restoring || entry.applied == nil) { continue }
            guard entry.owns(current) else {
                // 앱이 마지막으로 쓴 값과 다르면 사용자·다른 앱의 변경으로 보고 소유권 포기.
                preservedExternalChange = true
                entry.relinquished = true
                journal.entries[key] = entry
                try save(journal)
                continue
            }
            guard current != entry.original else { continue }
            let value = try entry.original.map { try PropertyListSerialization.propertyList(from: $0, format: nil) }
            entry.restoring = true
            journal.entries[key] = entry
            journal.needsRestart = true
            try save(journal)
            try restoreDockValue(key, value)
        }
        return preservedExternalChange
    }
}

enum NativeDockPreferencesError: LocalizedError {
    case sandboxed
    case commandFailed(executable: String, status: Int32)

    var errorDescription: String? {
        switch self {
        case .sandboxed:
            return String(localized: "Dock settings can’t be changed directly from a sandboxed environment.")
        case .commandFailed(let executable, let status):
            return String(format: String(localized: "%@ failed (status code %d)."), executable, status)
        }
    }
}
