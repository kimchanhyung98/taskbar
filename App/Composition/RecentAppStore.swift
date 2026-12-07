import AppKit
import Combine
import Foundation

/// 일반 앱의 실행·활성화 기록을 중복 없이 최근 순으로 저장.
@MainActor
final class RecentAppStore: ObservableObject {
    private static let historyLimit = 10
    @Published private var history: [String]
    private let defaults: UserDefaults
    private let key = "startMenuRecentBundleIDs"
    private let workspace: NSWorkspace
    private var observers = [NSObjectProtocol]()
    @Published private var limit: Int
    private var frequentUsage: FrequentAppUsage?
    private var tracksFrequency = false
    private var recordingEnabled = true
    private let saveDelay: UInt64
    private var pendingSave: Task<Void, Never>?
    private var historyChanged = false

    var bundleIDs: [String] { visibleApps { $0 } }

    /// 저장한 최근 기록에서 빈 값과 중복을 정리하고 설정한 개수만 표시.
    init(
        limit: Int = 5,
        defaults: UserDefaults = .standard,
        workspace: NSWorkspace = .shared,
        saveDelayNanoseconds: UInt64 = 60_000_000_000
    ) {
        self.defaults = defaults
        saveDelay = saveDelayNanoseconds
        self.workspace = workspace
        self.limit = min(Self.historyLimit, max(1, limit))
        let stored = defaults.stringArray(forKey: key) ?? []
        var seen = Set<String>()
        history = Array(stored.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(Self.historyLimit))
        if stored != history { defaults.set(history, forKey: key) }
    }

    /// 테마나 표시 개수를 바꿔도 저장된 최근 앱 순서를 유지.
    func setLimit(_ newValue: Int) {
        let count = min(Self.historyLimit, max(1, newValue))
        if limit != count { limit = count }
    }

    /// 제거된 앱은 건너뛰고 현재 열 수 있는 앱으로 표시 개수를 채운다.
    func visibleApps<App>(resolving resolve: @escaping (String) -> App?) -> [App] {
        Array(history.lazy.compactMap(resolve).prefix(limit))
    }

    /// Windows 10의 빈도 표시가 켜진 동안만 집계. 현재 전면 앱을 시작 기준으로 사용.
    /// 중지는 기존 기록을 보존하고 이후 실행·전환만 제외.
    func setRecordingEnabled(_ enabled: Bool) {
        guard recordingEnabled != enabled else { return }
        recordingEnabled = enabled
        flush()
        if enabled { frequentUsage?.beginSession(frontmostApp: workspace.frontmostApplication?.bundleIdentifier) }
    }

    /// 지연 저장을 취소하고 메모리·디스크의 두 기록을 함께 제거.
    func clearHistory() {
        pendingSave?.cancel()
        pendingSave = nil
        history = []
        historyChanged = false
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: FrequentAppUsage.storageKey)
        frequentUsage = tracksFrequency ? FrequentAppUsage(defaults: defaults) : nil
        frequentUsage?.beginSession(frontmostApp: workspace.frontmostApplication?.bundleIdentifier)
    }

    func setTracksFrequency(_ enabled: Bool) {
        guard enabled != tracksFrequency else { return }
        tracksFrequency = enabled
        if enabled {
            if frequentUsage == nil { frequentUsage = FrequentAppUsage(defaults: defaults) }
            frequentUsage?.beginSession(frontmostApp: workspace.frontmostApplication?.bundleIdentifier)
        }
    }

    func frequentAppIDs() -> [String] {
        guard tracksFrequency, let frequentUsage else { return [] }
        let ids = frequentUsage.rankedIDs()
        scheduleSaveIfNeeded()
        return ids
    }

    /// 자기 프로세스와 비일반 앱을 제외한 실행·활성화 알림만 한 번 구독.
    func start() {
        guard observers.isEmpty else { return }
        let center = workspace.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didActivateApplicationNotification] {
            observers.append(
                center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                    guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                        app.activationPolicy == .regular,
                        app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
                        let id = app.bundleIdentifier
                    else { return }
                    MainActor.assumeIsolated {
                        self?.record(id, activated: name == NSWorkspace.didActivateApplicationNotification)
                    }
                }
            )
        }
    }

    /// 남은 빈도 기록을 저장하고 실행·활성화 알림 구독 해제.
    func stop() {
        for observer in observers { workspace.notificationCenter.removeObserver(observer) }
        observers.removeAll()
        tracksFrequency = false
        flush()
    }

    deinit {
        for observer in observers { workspace.notificationCenter.removeObserver(observer) }
    }

    /// 빈도는 전면 전환만 집계하고, 최근 목록은 실행·전환 모두 반영.
    func record(_ bundleID: String, activated: Bool = false) {
        guard recordingEnabled, !bundleID.isEmpty else { return }
        if tracksFrequency && activated { frequentUsage?.activate(bundleID) }
        if history.first != bundleID {
            history = Array(([bundleID] + history.filter { $0 != bundleID }).prefix(Self.historyLimit))
            historyChanged = true
            if !tracksFrequency { saveRecentHistory() }
        }
        if tracksFrequency { scheduleSaveIfNeeded() }
    }

    func remove(_ bundleID: String) {
        guard history.contains(bundleID) else { return }
        history.removeAll { $0 == bundleID }
        historyChanged = true
        saveRecentHistory()
    }

    /// 첫 변경에서 한 번만 예약해 연속 전환 중에도 두 기록을 같은 시점에 저장.
    private func scheduleSaveIfNeeded() {
        guard pendingSave == nil, historyChanged || frequentUsage?.hasChanges == true else { return }
        pendingSave = Task { [weak self, saveDelay] in
            do { try await Task.sleep(nanoseconds: saveDelay) } catch { return }
            self?.flush()
        }
    }

    private func flush() {
        pendingSave?.cancel()
        pendingSave = nil
        saveRecentHistory()
        frequentUsage?.flush()
    }

    private func saveRecentHistory() {
        guard historyChanged else { return }
        defaults.set(history, forKey: key)
        historyChanged = false
    }
}
