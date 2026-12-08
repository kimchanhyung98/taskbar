import Combine
import Foundation

enum SettingsTab: String, CaseIterable {
    case general
    case advanced
    case diagnostics
    case about

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .advanced: return String(localized: "Advanced")
        case .diagnostics: return String(localized: "Diagnostics")
        case .about: return String(localized: "About")
        }
    }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .advanced: return "wrench.and.screwdriver"
        case .diagnostics: return "stethoscope"
        case .about: return "info.circle"
        }
    }
}

/// controller → SwiftUI 的选中页桥。controller 持有唯一一份 = 会话内记住所选标签；
/// **不落 UserDefaults**（与「设置窗口不跨重启记位置」同一条规矩）。
/// 量高探针必须共享这同一个实例，否则量的是别的页。
@MainActor
final class SettingsTabState: ObservableObject {
    @Published var selected: SettingsTab = .general
    @Published var pendingTheme: TaskbarTheme?

    func discardDrafts() { pendingTheme = nil }
}

@MainActor
final class DiagnosticsSession: ObservableObject {
    struct Request: Equatable {
        let generation: UInt64
        let includesTitles: Bool
    }

    @Published private(set) var includesTitles = false
    @Published private(set) var isCollecting = false
    @Published private(set) var collectionFailed = false
    @Published private(set) var report: String?
    @Published private(set) var collectedAt: Date?
    @Published private(set) var showsCopied = false
    private var generation: UInt64 = 0
    private var copiedToken: UInt64 = 0
    private var isOpen = true
    private(set) var issueRows: [IssueLogEntry] = []
    /// Collapsed on every open, like the titles switch: the session dies with the window.
    @Published var issuesExpanded = false

    func loadIssues(from log: IssueLog = .shared) {
        issueRows = IssueList.rows(log.entries())
    }

    func setIncludesTitles(_ value: Bool) {
        guard value != includesTitles else { return }
        includesTitles = value
        invalidate()
    }

    func begin() -> Request? {
        guard isOpen, !isCollecting else { return nil }
        generation &+= 1
        copiedToken &+= 1
        report = nil
        collectedAt = nil
        showsCopied = false
        collectionFailed = false
        isCollecting = true
        return Request(generation: generation, includesTitles: includesTitles)
    }

    @discardableResult
    func complete(_ request: Request, text: String) -> Bool {
        guard isOpen, isCollecting, request.generation == generation, request.includesTitles == includesTitles else {
            return false
        }
        isCollecting = false
        guard !text.isEmpty else {
            collectionFailed = true
            return true
        }
        report = text
        collectedAt = Date()
        return true
    }

    func collect(using collector: (Bool, @escaping (String) -> Void) -> Void) {
        guard let request = begin() else { return }
        collector(request.includesTitles) { [weak self] text in
            self?.complete(request, text: text)
        }
    }

    /// Flips the copy button to its confirmation for two seconds; a later copy restarts the clock.
    func markCopied() {
        copiedToken &+= 1
        let token = copiedToken
        showsCopied = true
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard let self, self.copiedToken == token else { return }
            self.showsCopied = false
        }
    }

    func close() {
        isOpen = false
        includesTitles = false
        invalidate()
    }

    private func invalidate() {
        generation &+= 1
        copiedToken &+= 1
        isCollecting = false
        collectionFailed = false
        report = nil
        collectedAt = nil
        showsCopied = false
    }
}
