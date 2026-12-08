import AppKit
import SwiftUI

struct InformationSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var telemetry: TelemetryRecorder
    @ObservedObject var diagnostics: DiagnosticsSession
    let collectDiagnostics: (Bool, @escaping (String) -> Void) -> Void
    let onShowDebugConsole: () -> Void
    let onExportDebugSnapshot: () -> Void
    @State private var confirmingReset = false
    @State private var resetError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            SettingsSection(title: String(localized: "Updates")) {
                HStack {
                    Text(coordinator.versionTitle ?? "—").foregroundStyle(.secondary)
                    Spacer()
                }
                Divider()
                SettingsToggle(
                    title: String(localized: "Check for updates automatically"),
                    isOn: Binding(
                        get: { coordinator.automaticallyChecksForUpdates },
                        set: { coordinator.automaticallyChecksForUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable)
                SettingsToggle(
                    title: String(localized: "Download and install updates automatically"),
                    isOn: Binding(
                        get: { coordinator.automaticallyDownloadsUpdates },
                        set: { coordinator.automaticallyDownloadsUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable || !coordinator.automaticallyChecksForUpdates)
                SettingsToggle(
                    title: String(localized: "Receive beta updates"),
                    help: String(
                        localized:
                            "Applies to new update checks. Updates already found or downloaded may still be installed."
                    ),
                    isOn: Binding(
                        get: { coordinator.receivesBetaUpdates },
                        set: { coordinator.receivesBetaUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable)
                HStack {
                    if let version = coordinator.pendingUpdateVersion { Text(version).foregroundStyle(.secondary) }
                    Spacer()
                    Button(
                        coordinator.isPendingUpdateReadyToInstall
                            ? String(localized: "Restart to Update") : String(localized: "Check for Updates…"),
                        action: coordinator.checkForUpdates
                    ).disabled(!coordinator.canCheckForUpdates)
                }
            }
            SettingsSection(
                title: String(localized: "Diagnostics"),
                help: String(
                    localized:
                        "The windows, permissions and settings Taskbar currently sees. Your home directory is shown as ~."
                )
            ) {
                SettingsToggle(
                    title: String(localized: "Include Window Titles"),
                    isOn: Binding(get: { diagnostics.includesTitles }, set: diagnostics.setIncludesTitles)
                )
                SettingsToggle(
                    title: String(localized: "Share diagnostic summaries"),
                    help: String(
                        localized:
                            "Send counts of important problems and selected settings to PostHog. Window titles, app names, search terms, and paths are excluded."
                    ),
                    isOn: Binding(get: { telemetry.isEnabled }, set: telemetry.setEnabled)
                )
                .disabled(!telemetry.isAvailable && !telemetry.isEnabled)
                if diagnostics.report != nil || diagnostics.isCollecting {
                    DiagnosticsReportTextView(text: diagnostics.report ?? "").frame(height: 200)
                        .overlay { if diagnostics.isCollecting { ProgressView().controlSize(.small) } }
                }
                diagnosticsActionRow
                Divider()
                recentIssuesSection
            }
            SettingsSection(title: "") {
                HStack {
                    Text("Restore Defaults")
                    Spacer()
                    Button("Reset Settings", role: .destructive) { confirmingReset = true }
                        .buttonStyle(DestructiveSettingsButtonStyle())
                }
            }
            #if DEBUG
            SettingsSection(title: String(localized: "Development")) {
                HStack {
                    Button("Debug Console", action: onShowDebugConsole)
                    Button("Export Snapshot", action: onExportDebugSnapshot)
                }
            }
            #endif
        }
        .onAppear { diagnostics.loadIssues() }
        .alert(String(localized: "Reset Taskbar settings?"), isPresented: $confirmingReset) {
            Button("Cancel", role: .cancel) {}
            Button("Reset Settings", role: .destructive) {
                if case .failure = coordinator.resetTaskbarSettings() { resetError = true }
            }
        } message: {
            Text(
                "Taskbar and Start menu settings will return to the current theme’s defaults. Start menu pins will be replaced with the apps pinned in your Dock, in Dock order. Taskbar pins, window order, recent app history, language, login, update, and Dock settings are kept."
            )
        }
        .alert(String(localized: "Couldn’t Reset Taskbar Settings"), isPresented: $resetError) {
            Button("OK") {}
        } message: {
            Text("The keyboard shortcuts could not be reset. Your theme and saved settings have been kept.")
        }
    }

    private var recentIssuesSection: some View {
        DisclosureGroup(isExpanded: $diagnostics.issuesExpanded) {
            if diagnostics.issueRows.isEmpty {
                Text(
                    telemetry.isEnabled
                        ? String(localized: "Taskbar hasn't noticed anything unusual in the last two weeks.")
                        : String(
                            localized:
                                "Automatic problem recording is off. You can still collect and copy a diagnostic report."
                        )
                )
                .font(.callout).foregroundStyle(.secondary)
            } else {
                ForEach(Array(diagnostics.issueRows.prefix(20).enumerated()), id: \.offset) { _, entry in
                    issueRow(entry)
                }
            }
        } label: {
            Text("Event Log")
        }
    }

    private func issueRow(_ entry: IssueLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(issueRowText(entry))
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(entry.kind.statusLabel)
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    /// 문제 발생 시각·앱 이름·설명·횟수를 한 행의 진단 문구로 구성.
    private func issueRowText(_ entry: IssueLogEntry) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return [
            formatter.string(from: entry.ts), AppDisplayNameResolver.displayName(for: entry.bundleID),
            entry.kind.sentence, String(format: String(localized: "%d times"), entry.count),
        ].joined(separator: " · ")
    }

    /// 창을 연 뒤 콘텐츠가 늘어나도 잘리지 않도록 빈 상태·수집 중·완료 상태의 보고서 높이 고정.
    private static let diagnosticsReportHeight: CGFloat = 200

    private var diagnosticsActionRow: some View {
        HStack(spacing: 12) {
            if diagnostics.isCollecting || diagnostics.collectedAt != nil || diagnostics.collectionFailed {
                Text(diagnosticsStatusText).font(.caption).foregroundStyle(.secondary)
            }
            Button(
                diagnostics.report == nil
                    ? String(localized: "View Diagnostic Report") : String(localized: "Collect Again"),
                action: refreshDiagnostics
            )
            .disabled(diagnostics.isCollecting)
            Spacer()
            Button(action: copyDiagnostics) {
                if diagnostics.showsCopied {
                    Label("Copied", systemImage: "checkmark")
                } else {
                    Text("Copy Report")
                }
            }
            .disabled(diagnostics.report == nil)
        }
    }

    private var diagnosticsStatusText: String {
        if diagnostics.collectionFailed {
            return String(localized: "Couldn’t collect diagnostics. Try collecting again.")
        }
        guard !diagnostics.isCollecting, let collectedAt = diagnostics.collectedAt else {
            return diagnostics.isCollecting ? String(localized: "Collecting…") : String(localized: "Not collected")
        }
        let time = DateFormatter.localizedString(from: collectedAt, dateStyle: .none, timeStyle: .short)
        return String(format: String(localized: "Collected at %@"), time)
    }

    /// 현재 제목 포함 범위로 진단 세션의 수집 요청 시작.
    private func refreshDiagnostics() {
        diagnostics.collect(using: collectDiagnostics)
    }

    /// 완성된 보고서만 클립보드에 복사하고 완료 표시 갱신.
    private func copyDiagnostics() {
        guard let report = diagnostics.report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        diagnostics.markCopied()
    }

}

private struct DiagnosticsReportTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        // 팩토리의 콘텐츠 크기·초기 스크롤 설정으로 보고서를 첫 줄부터 표시.
        let scrollView = NSTextView.scrollableTextView()
        scrollView.borderType = .bezelBorder
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            textView.textContainerInset = NSSize(width: 6, height: 6)
        }
        return scrollView
    }

    /// 보고서 내용이 바뀐 경우에만 문자열을 교체하고 첫 줄로 이동.
    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        textView.scrollToBeginningOfDocument(nil)
    }
}
