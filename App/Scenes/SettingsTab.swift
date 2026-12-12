import Combine
import Foundation

enum SettingsTab: String, CaseIterable {
    case general, taskbar, startMenu, display, dock, information

    var title: String {
        switch self {
        case .general: return String(localized: "General")
        case .taskbar: return String(localized: "Taskbar")
        case .startMenu: return String(localized: "Start Menu")
        case .display: return String(localized: "Displays & Windows")
        case .dock: return "Dock"
        case .information: return String(localized: "Information")
        }
    }

    /// 머리말의 i 버튼에서 보여 주는 영역 요약.
    var help: String {
        switch self {
        case .general:
            return String(
                localized:
                    "Reapply a configuration to restore its defaults without changing pinned apps. Reset Settings in Information also replaces Start menu pins with apps from the Dock."
            ) + "\n\n"
                + String(
                    localized:
                        "At startup, ~/.config/taskbar/settings.json is applied when its contents change. The file is never modified."
                )
        case .taskbar:
            return String(
                localized:
                    "The shortcut switches between Always Visible and the last auto-hide delay. With Never Wake, use the shortcut to show the taskbar again."
            )
        case .startMenu:
            return String(
                localized:
                    "Hiding a list doesn’t clear its history. To stop recording app usage, turn off recording. Clearing app history leaves pinned apps and files in place."
            )
        case .display:
            return String(
                localized:
                    "Both overlap settings require an always-visible taskbar. To reduce flicker, Taskbar detects full-screen buttons, shortcuts, and gestures for switching desktops. It does not record typed text."
            )
        case .dock:
            return String(
                localized:
                    "Hiding the Dock is temporary. Position and minimization changes are saved in macOS and stay in effect after you quit Taskbar."
            )
        case .information:
            return String(
                localized:
                    "Taskbar uses PostHog to send the developer issue and recovery types and counts, selected settings, and the days Taskbar runs. Each summary includes a random installation ID, the time, Taskbar version and release channel, and major macOS version.\n\nTurning sharing off stops recording new issues. Saved issues stay on this Mac. Unsaved issues are discarded. The diagnostic report is never sent automatically."
            )
        }
    }

    var symbol: String {
        switch self {
        case .general: return "house"
        case .taskbar: return "dock.rectangle"
        case .startMenu: return "square.grid.2x2"
        case .display: return "display"
        case .dock: return "ellipsis.rectangle"
        case .information: return "info.circle"
        }
    }

    /// 사이드바의 시스템 묶음. 나머지는 앱 구성 묶음에 표시.
    var isSystem: Bool { self == .dock || self == .information }
}

@MainActor
final class SettingsTabState: ObservableObject {
    @Published var selected: SettingsTab = .general
    @Published var pendingTheme: TaskbarTheme?

    func discardDrafts() {
        pendingTheme = nil
    }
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
    @Published private(set) var issueRows: [IssueLogEntry] = []
    /// 창마다 새 세션을 사용하므로 제목 포함 설정과 함께 매번 접힌 상태로 시작.
    @Published var issuesExpanded = false

    /// 진단 세션에 표시할 현재 문제 로그를 최신순 행 목록으로 구성.
    func loadIssues(from log: IssueLog = .shared) {
        issueRows = IssueList.rows(log.entries())
    }

    /// 제목 포함 범위가 바뀌면 이전 보고서와 진행 중 수집 결과 무효화.
    func setIncludesTitles(_ value: Bool) {
        guard value != includesTitles else { return }
        includesTitles = value
        invalidate()
    }

    /// 열린 세션에서 중복 수집을 막고 새 요청의 세대와 제목 포함 범위 확정.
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

    /// 현재 세대·범위에 대응하는 결과만 받아 닫힌 창이나 이전 요청의 결과 폐기.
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

    /// 수집기 완료 시 요청 토큰으로 유효성을 검사한 뒤 결과 반영.
    func collect(using collector: (Bool, @escaping (String) -> Void) -> Void) {
        guard let request = begin() else { return }
        collector(request.includesTitles) { [weak self] text in
            self?.complete(request, text: text)
        }
    }

    /// 복사 완료 표시를 2초 유지하고 다시 복사하면 대기 시간을 새로 시작.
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

    /// 창을 닫을 때 제목 포함을 해제하고 수집·복사 표시의 지연 갱신 무효화.
    func close() {
        isOpen = false
        includesTitles = false
        invalidate()
    }

    /// 세대를 바꿔 이전 콜백을 차단하고 보고서와 일시 상태 초기화.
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
