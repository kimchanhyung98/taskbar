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
    @State private var showsReport = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection(title: String(localized: "Updates")) {
                SettingsRow(title: coordinator.versionTitle ?? "—", detail: coordinator.pendingUpdateVersion) {
                    Button(
                        coordinator.isPendingUpdateReadyToInstall
                            ? String(localized: "Restart to Update") : String(localized: "Check for Updates…"),
                        action: coordinator.checkForUpdates
                    ).disabled(!coordinator.canCheckForUpdates)
                }
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Check for updates automatically"),
                    isOn: Binding(
                        get: { coordinator.automaticallyChecksForUpdates },
                        set: { coordinator.automaticallyChecksForUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable)
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Download and install updates automatically"),
                    isOn: Binding(
                        get: { coordinator.automaticallyDownloadsUpdates },
                        set: { coordinator.automaticallyDownloadsUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable || !coordinator.automaticallyChecksForUpdates)
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Receive beta updates"),
                    detail: String(
                        localized:
                            "Applies to new update checks. Updates already found or downloaded may still be installed."
                    ),
                    isOn: Binding(
                        get: { coordinator.receivesBetaUpdates },
                        set: { coordinator.receivesBetaUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable)
            }
            SettingsSection(title: String(localized: "Diagnostics")) {
                SettingsToggle(
                    title: String(localized: "Include Window Titles"),
                    isOn: Binding(get: { diagnostics.includesTitles }, set: diagnostics.setIncludesTitles)
                )
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Share diagnostic summaries"),
                    detail: String(
                        localized:
                            "Send counts of important problems and selected settings to PostHog. Window titles, app names, search terms, and paths are excluded."
                    ),
                    isOn: Binding(get: { telemetry.isEnabled }, set: telemetry.setEnabled)
                )
                .disabled(!telemetry.isAvailable && !telemetry.isEnabled)
                SettingsDivider()
                SettingsRow(title: String(localized: "Diagnostic Report"), detail: Self.reportDetail) {
                    Button("View Diagnostic Report") {
                        showsReport = true
                        refreshDiagnostics()
                    }
                }
                SettingsDivider()
                recentIssuesSection
            }
            SettingsSection(title: String(localized: "Restore Defaults")) {
                SettingsRow(
                    title: String(
                        localized: "Return Taskbar and Start menu settings to the current configuration’s defaults."
                    )
                ) {
                    Button("Reset Settings", role: .destructive) { confirmingReset = true }
                        .buttonStyle(SettingsButtonStyle(kind: .danger))
                }
            }
            #if DEBUG
            SettingsSection(title: String(localized: "Development")) {
                SettingsRow(title: String(localized: "Debug builds only")) {
                    Button("Debug Console", action: onShowDebugConsole)
                    Button("Export Snapshot", action: onExportDebugSnapshot)
                }
            }
            #endif
        }
        .onAppear { diagnostics.loadIssues() }
        .sheet(isPresented: $showsReport) { reportSheet }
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

    private static var reportDetail: String {
        String(
            localized:
                "The windows, permissions and settings Taskbar currently sees. Your home directory is shown as ~."
        )
    }

    /// 펼치면 회색 띠 안에 최근 문제를 고정폭 글꼴로 표시.
    private var recentIssuesSection: some View {
        VStack(spacing: 0) {
            Button {
                diagnostics.issuesExpanded.toggle()
            } label: {
                SettingsRow(title: String(localized: "Event Log")) {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .foregroundColor(SettingsPalette.ink3)
                        .rotationEffect(.degrees(diagnostics.issuesExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(
                Text(diagnostics.issuesExpanded ? String(localized: "On") : String(localized: "Off"))
            )
            if diagnostics.issuesExpanded {
                SettingsDivider()
                VStack(alignment: .leading, spacing: 6) {
                    if diagnostics.issueRows.isEmpty {
                        Text(
                            telemetry.isEnabled
                                ? String(localized: "Taskbar hasn't noticed anything unusual in the last two weeks.")
                                : String(
                                    localized:
                                        "Automatic problem recording is off. You can still collect and copy a diagnostic report."
                                )
                        )
                        .font(.system(size: 11)).foregroundColor(SettingsPalette.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                    } else {
                        ForEach(Array(diagnostics.issueRows.prefix(20).enumerated()), id: \.offset) { _, entry in
                            issueRow(entry)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsPalette.subtle)
            }
        }
    }

    private func issueRow(_ entry: IssueLogEntry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(Self.issueTimeFormatter.string(from: entry.ts)).foregroundColor(SettingsPalette.ink4)
            Text(issueRowText(entry)).foregroundColor(SettingsPalette.ink2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(entry.kind.statusLabel).foregroundColor(SettingsPalette.ink3)
        }
        .font(.system(size: 11, design: .monospaced))
    }

    private static let issueTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter
    }()

    /// 문제가 발생한 앱 이름·설명·횟수를 한 행의 진단 문구로 구성. 시각은 앞 열에 따로 표시.
    private func issueRowText(_ entry: IssueLogEntry) -> String {
        [
            AppDisplayNameResolver.displayName(for: entry.bundleID),
            entry.kind.sentence, String(format: String(localized: "%d times"), entry.count),
        ].joined(separator: " · ")
    }

    /// 열 때마다 새로 수집하는 보고서 확인창. 열린 상태에서도 다시 수집 가능.
    private var reportSheet: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Diagnostic Report").font(.system(size: 14, weight: .semibold))
                Text(Self.reportDetail).font(.system(size: 11.5)).foregroundColor(SettingsPalette.ink3)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            SettingsDivider()
            DiagnosticsReportTextView(text: diagnostics.report ?? "")
                .frame(height: Self.diagnosticsReportHeight)
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(RoundedRectangle(cornerRadius: 8).fill(SettingsPalette.subtle))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SettingsPalette.hairline))
                .overlay { if diagnostics.isCollecting { ProgressView().controlSize(.small) } }
                .padding(.horizontal, 18).padding(.vertical, 14)
            SettingsDivider()
            HStack(spacing: 8) {
                Text(diagnosticsStatusText).font(.system(size: 11)).foregroundColor(SettingsPalette.ink3)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button("Collect Again", action: refreshDiagnostics).disabled(diagnostics.isCollecting)
                Button(action: copyDiagnostics) {
                    if diagnostics.showsCopied {
                        Label("Copied", systemImage: "checkmark")
                    } else {
                        Text("Copy Report")
                    }
                }
                .disabled(diagnostics.report == nil)
                Button("OK") { showsReport = false }.keyboardShortcut(.defaultAction)
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(SettingsPalette.subtle)
        }
        .font(.system(size: 11.5))
        .foregroundColor(SettingsPalette.ink)
        .buttonStyle(SettingsButtonStyle())
        .frame(width: 520)
        .background(SettingsPalette.card)
    }

    /// 창을 연 뒤 콘텐츠가 늘어나도 잘리지 않도록 빈 상태·수집 중·완료 상태의 보고서 높이 고정.
    private static let diagnosticsReportHeight: CGFloat = 280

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
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        if let textView = scrollView.documentView as? NSTextView {
            textView.isEditable = false
            textView.isSelectable = true
            textView.drawsBackground = false
            textView.font = .monospacedSystemFont(ofSize: 10.5, weight: .regular)
            textView.textColor = .settings(light: 0x555555, dark: 0xCCCCCC)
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
