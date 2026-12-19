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
                SettingsRow(
                    title: coordinator.versionTitle ?? "—",
                    detail: coordinator.pendingUpdateVersion.map {
                        String(format: String(localized: "Update available: %@"), $0)
                    }
                ) {
                    Button(
                        coordinator.isPendingUpdateReadyToInstall
                            ? String(localized: "Restart to Update") : String(localized: "Check for Updates…"),
                        action: coordinator.checkForUpdates
                    ).disabled(!coordinator.canCheckForUpdates)
                }
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Check for updates automatically"),
                    detail: coordinator.isUpdaterAvailable && !coordinator.automaticallyChecksForUpdates
                        ? String(localized: "Turn this on to enable the automatic download option.") : nil,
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
                            "Include prerelease versions in future checks. Turning this off won’t cancel updates already found or downloaded."
                    ),
                    isOn: Binding(
                        get: { coordinator.receivesBetaUpdates },
                        set: { coordinator.receivesBetaUpdates = $0 }
                    )
                ).disabled(!coordinator.isUpdaterAvailable)
            }
            SettingsSection(title: String(localized: "Diagnostics")) {
                SettingsToggle(
                    title: String(localized: "Share diagnostics with the developer"),
                    detail: telemetry.isAvailable
                        ? String(
                            localized:
                                "To help improve Taskbar, record issues on this Mac and share issue counts and selected settings. Window titles, app names, searches, and paths are excluded."
                        )
                        : String(localized: "Diagnostic sharing is unavailable in this build."),
                    isOn: Binding(
                        get: { telemetry.isEnabled },
                        set: { enabled in
                            telemetry.setEnabled(enabled)
                            diagnostics.loadIssues()
                        }
                    )
                )
                .disabled(!telemetry.isAvailable && !telemetry.isEnabled)
                SettingsDivider()
                recentIssuesSection
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Include window titles in the report"),
                    detail: String(
                        localized:
                            "Titles stay in the report on this Mac. This option turns off when you close Settings."
                    ),
                    isOn: Binding(get: { diagnostics.includesTitles }, set: diagnostics.setIncludesTitles)
                )
                SettingsDivider()
                SettingsRow(
                    title: String(localized: "Diagnostic Report"),
                    detail: String(
                        localized:
                            "View and copy a local report of windows, permissions, and settings. It isn’t sent automatically."
                    )
                ) {
                    Button("View") {
                        showsReport = true
                        refreshDiagnostics()
                    }
                    .accessibilityLabel(Text("View Diagnostic Report"))
                }
            }
            SettingsSection(title: String(localized: "Restore Defaults")) {
                SettingsRow(
                    title: String(
                        format: String(localized: "Restore the defaults for %@"),
                        store.theme.displayName
                    ),
                    detail: String(
                        localized: "Start menu pins will match the apps and order in your Dock. Taskbar pins are kept."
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
                String(
                    format: String(
                        localized:
                            "This resets the taskbar, Start menu, display layout, appearance, and shortcuts. Dock apps replace Start menu pins in Dock order. If the Dock list is unreadable, invalid, or has more than %d apps, current pins are kept. Taskbar pins, app history, language, and system settings are kept."
                    ),
                    TaskbarConfiguration.maximumPins
                )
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
                "Your home folder appears as ~. Check the contents before sharing the report."
        )
    }

    /// 펼치면 회색 띠 안에 최근 문제를 고정폭 글꼴로 표시.
    private var recentIssuesSection: some View {
        VStack(spacing: 0) {
            Button {
                diagnostics.issuesExpanded.toggle()
            } label: {
                SettingsRow(title: String(localized: "Recent issues")) {
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .semibold))
                        .foregroundColor(SettingsPalette.ink3)
                        .rotationEffect(.degrees(diagnostics.issuesExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(
                Text(diagnostics.issuesExpanded ? String(localized: "Expanded") : String(localized: "Collapsed"))
            )
            if diagnostics.issuesExpanded {
                SettingsDivider()
                VStack(alignment: .leading, spacing: 6) {
                    if diagnostics.issueRows.isEmpty {
                        Text(
                            telemetry.isEnabled || !telemetry.isAvailable
                                ? String(localized: "No issues were recorded in the last two weeks.")
                                : String(
                                    localized:
                                        "Turn on diagnostic sharing to record issues on this Mac."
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
