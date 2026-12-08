import AppKit
import SwiftUI

struct SettingsWindowView: View {
    static let contentWidth: CGFloat = 560

    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var telemetry: TelemetryRecorder
    @ObservedObject var tabState: SettingsTabState
    @ObservedObject var diagnostics: DiagnosticsSession
    let collectDiagnostics: (Bool, @escaping (String) -> Void) -> Void
    /// 「通用」页那颗「重新打开新手引导」按钮的动作。**不给默认值**：这里没有任何测试
    /// 会检查 SwiftUI 调用点，给了默认值就等于让"漏传"编译通过（AGENTS.md 的 no-default 铁律）。
    let onShowWelcomeGuide: () -> Void

    var body: some View {
        // ScrollView 保留作小屏兜底：每页正常都短于一屏，量高把窗口撑到内容高度，滚动不出现。
        // **指示器必须关**：滚动条样式为「自动」且接了鼠标时是占位式的，出现时吃掉约 15pt 可视宽，
        // 切页动画那 0.2 秒内容溢出 → 滚动条在位 → 整页水平平移一下。内层也不许写死宽度（见下）。
        ScrollView(.vertical, showsIndicators: false) {
            SettingsWindowContent(
                store: store,
                coordinator: coordinator,
                telemetry: telemetry,
                tabState: tabState,
                diagnostics: diagnostics,
                collectDiagnostics: collectDiagnostics,
                onShowWelcomeGuide: onShowWelcomeGuide
            )
        }
        .frame(width: Self.contentWidth)
    }
}

struct SettingsWindowContent: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var telemetry: TelemetryRecorder
    @ObservedObject var tabState: SettingsTabState
    @ObservedObject var diagnostics: DiagnosticsSession
    let collectDiagnostics: (Bool, @escaping (String) -> Void) -> Void
    let onShowWelcomeGuide: () -> Void

    @State private var presentedAlert: SettingsAlert?
    @State private var confirmsHistoryDeletion = false
    @State private var heightToken: UInt64?
    @State private var isApplyingDockMinimize = false

    var body: some View {
        Group {
            switch tabState.selected {
            case .general: generalPane
            case .advanced:
                advancedPane
                    .task { await coordinator.refreshDockMinimizePreferences() }
                    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) {
                        _ in
                        Task { await coordinator.refreshDockMinimizePreferences() }
                    }
            case .diagnostics: diagnosticsPane
            case .about: aboutPane
            }
        }
        // No padding here: each pane brings its own, because the system form already insets
        // its boxes (`systemForm`) and the macOS 12 layouts pad by `Self.paneMargin`.
        // **不许写死宽度**：外面套着 ScrollView，刚性宽度在可视区变窄时会被居中 = 整页平移。
        // 弹性宽度下左边缘恒在 padding 处，最多重排换行。测高探针给的仍是 contentWidth 的提案。
        .frame(maxWidth: .infinity, alignment: .leading)
        .disabled(coordinator.isChangingActivation)
        .onAppear {
            guard let error = StartupConfiguration.launchError else { return }
            StartupConfiguration.launchError = nil
            presentedAlert = SettingsAlert(
                title: String(localized: "Configuration Error"),
                message: String(
                    localized: "Couldn’t apply ~/.config/taskbar/settings.json. Existing settings were kept."
                )
                    + "\n\n" + error.localizedDescription
            )
        }
        .onReceive(store.objectWillChange) { tabState.pendingTheme = nil }
        .alert(item: $presentedAlert) { alert in
            guard let actionTitle = alert.actionTitle, let action = alert.action else {
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    dismissButton: .default(Text("OK"))
                )
            }
            return Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                primaryButton: .default(Text(actionTitle), action: action),
                secondaryButton: .cancel(Text("Later"))
            )
        }
    }

    /// Every pane is the system's own grouped `Form` on macOS 13+ (`systemForm`), so radius,
    /// fill and dividers follow each OS release; macOS 12 has no grouped form and keeps the
    /// hand-built layouts in the `else` branches.
    ///
    /// 「通用」页: three boxes — app-wide (scroll reversal included: it acts system-wide),
    /// Taskbar, Keyboard Shortcuts; label leading, control trailing — with the setup-guide
    /// entry under them. Rows carry no grey note; the one
    /// disclosure this page owes (scroll reversal) sits behind that row's help button.
    private var generalPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Toggle(
                "Enabled",
                isOn: Binding(
                    get: { store.isEnabled },
                    set: { enabled in
                        coordinator.setEnabled(enabled) { error in
                            presentedAlert = SettingsAlert(
                                title: String(localized: "Couldn’t Change Activation"),
                                message: error.localizedDescription
                            )
                        }
                    }
                )
            )
            .toggleStyle(.switch)
            .padding(.horizontal, Self.paneMargin)
            .padding(.top, Self.paneMargin)
            GeneralSettingsPane(store: store, coordinator: coordinator, session: tabState)
                .padding(.horizontal, Self.paneMargin)
                .padding(.top, Self.paneMargin)
            ConfigurationFileControls(coordinator: coordinator)
                .padding(.horizontal, Self.paneMargin)
                .padding(.top, Self.paneMargin)
            generalControls
        }
    }

    @ViewBuilder
    private var generalControls: some View {
        if #available(macOS 13.0, *) {
            VStack(alignment: .trailing, spacing: 0) {
                systemForm {
                    Section {
                        languagePicker
                        // Plain stacks, not `LabeledContent`: that aligns on the text baseline,
                        // which an AppKit-backed control lacks — the recorder drops below its
                        // own label.
                        HStack {
                            Text("Appearance")
                            Spacer(minLength: 12)
                            appearanceCards
                        }
                        showMenuBarIconToggle.toggleStyle(.switch)
                    }
                    // Headers as `Text`: Scripts/check_localization.py scans `Text(` literals,
                    // not `Section(`.
                    Section {
                        showsBadgesToggle
                            .toggleStyle(.switch)
                        badgeAttentionToggle
                            .toggleStyle(.switch)
                    } header: {
                        Text("Taskbar")
                    }
                    Section {
                        startMenuLayoutControls
                        showRecentAppsToggle.toggleStyle(.switch)
                        recentAppLimitPicker
                        recordAppUsageToggle.toggleStyle(.switch)
                        clearAppHistoryRow
                    } header: {
                        Text("Start Menu")
                    }
                    Section {
                        HStack {
                            Text("Show/hide taskbar")
                            Spacer(minLength: 12)
                            hotKeyControls
                        }
                        HStack {
                            Text("Open Start menu")
                            Spacer(minLength: 12)
                            startMenuHotKeyControls
                        }
                    } header: {
                        Text("Keyboard Shortcuts")
                    }
                }
                welcomeGuideButton
                    .padding(.trailing, Self.paneMargin)
            }
            .padding(.bottom, Self.paneMargin)
        } else {
            settingsPane {
                settingsGroup {
                    groupRow {
                        Text("Language")
                    } control: {
                        languagePicker
                            .labelsHidden()
                            .fixedSize()
                    }
                    Divider().opacity(0.5)
                    groupRow {
                        Text("Appearance")
                    } control: {
                        appearanceCards
                    }
                    Divider().opacity(0.5)
                    showMenuBarIconToggle.toggleStyle(.switch).controlSize(.small)
                }
                settingsSection("Taskbar") {
                    settingsGroup {
                        showsBadgesToggle
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        Divider().opacity(0.5)
                        badgeAttentionToggle
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }
                settingsSection("Start Menu") {
                    settingsGroup {
                        startMenuLayoutControls.padding(.vertical, 8)
                        Divider().opacity(0.5)
                        showRecentAppsToggle
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.vertical, 11)
                        Divider().opacity(0.5)
                        recentAppLimitPicker.padding(.vertical, 11)
                        Divider().opacity(0.5)
                        recordAppUsageToggle
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .padding(.vertical, 11)
                        Divider().opacity(0.5)
                        clearAppHistoryRow.padding(.vertical, 11)
                    }
                }
                settingsSection("Keyboard Shortcuts") {
                    settingsGroup {
                        groupRow {
                            Text("Show/hide taskbar")
                        } control: {
                            hotKeyControls
                        }
                        Divider().opacity(0.5)
                        groupRow {
                            Text("Open Start menu")
                        } control: {
                            startMenuHotKeyControls
                        }
                    }
                }
                HStack {
                    Spacer()
                    welcomeGuideButton
                }
            }
            .padding(Self.paneMargin)
        }
    }

    /// Distance from the window edge to a pane's content, boxes included.
    private static let paneMargin: CGFloat = 28
    /// Margin a grouped `Form` keeps around its boxes.
    private static let systemFormMargin: CGFloat = 20

    /// A pane as the system's grouped form, its boxes `paneMargin` from the window's top and
    /// sides. The form's own bottom margin is left as is — what follows decides the rest.
    @available(macOS 13.0, *)
    private func systemForm<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        Form(content: content)
            .formStyle(.grouped)
            // The window is sized to its content and the page scrolls as a whole; a form that
            // scrolls by itself has no height to measure.
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            .padding([.horizontal, .top], Self.paneMargin - Self.systemFormMargin)
    }

    /// Bottom padding for a pane that ends with its form.
    private static let afterFormMargin = paneMargin - systemFormMargin

    @ViewBuilder
    private var advancedPane: some View {
        if #available(macOS 13.0, *) {
            systemForm {
                Section {
                    fullscreenIntentToggle
                } footer: {
                    Text(fullscreenIntentNote)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Section {
                    generalWindowLiftToggle
                } footer: {
                    Text(generalWindowLiftNote)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                Section {
                    taskbarControls
                } header: {
                    Text("Customization")
                }
                Section {
                    minimizeControls
                } header: {
                    Text("Minimization")
                } footer: {
                    Text("These system preferences remain in effect when Taskbar is paused or quits.")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, Self.afterFormMargin)
        } else {
            settingsPane {
                settingRow(note: fullscreenIntentNote) {
                    fullscreenIntentToggle
                }
                settingRow(note: generalWindowLiftNote) {
                    generalWindowLiftToggle
                }
                settingsSection("Customization") {
                    settingsGroup {
                        taskbarControls
                            .padding(.vertical, 11)
                    }
                }
                settingsSection("Minimization") {
                    settingsGroup { minimizeControls.padding(.vertical, 11) }
                    Text("These system preferences remain in effect when Taskbar is paused or quits.")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(Self.paneMargin)
        }
    }

    private var minimizeControls: some View {
        Group {
            if let preferences = coordinator.dockMinimizePreferences {
                Picker(
                    String(localized: "Minimize effect"),
                    selection: Binding(
                        get: { preferences.effect },
                        set: { applyDockMinimize(effect: $0) }
                    )
                ) {
                    ForEach(DockMinimizeEffect.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.menu)
                Toggle(
                    "Minimize windows into application icon",
                    isOn: Binding(
                        get: { preferences.intoApplication },
                        set: { applyDockMinimize(into: $0) }
                    )
                )
                .toggleStyle(.switch)
            } else {
                Text("Couldn’t read Dock settings.").foregroundStyle(.secondary)
            }
        }
        .disabled(!store.isEnabled || coordinator.isChangingActivation || isApplyingDockMinimize)
    }

    private func applyDockMinimize(effect: DockMinimizeEffect? = nil, into: Bool? = nil) {
        guard store.isEnabled, !coordinator.isChangingActivation, !isApplyingDockMinimize else { return }
        isApplyingDockMinimize = true
        Task { @MainActor in
            let error = await coordinator.applyDockMinimize(effect: effect, intoApplication: into)
            isApplyingDockMinimize = false
            if let error {
                presentedAlert = SettingsAlert(
                    title: String(localized: "Couldn’t Change Dock Settings"),
                    message: error.localizedDescription
                )
            }
        }
    }

    private var generalWindowLiftNote: String {
        String(
            localized:
                "After you finish moving or resizing a regular window, reduce its height if it overlaps the taskbar."
        )
    }

    private var generalWindowLiftToggle: some View {
        Toggle(
            "Keep regular windows above the taskbar",
            isOn: binding(
                get: { store.generalWindowLiftEnabled },
                set: store.setGeneralWindowLiftEnabled
            )
        )
    }

    private var fullscreenIntentToggle: some View {
        Toggle(
            "Predict full-screen transitions to prevent taskbar flicker",
            isOn: binding(
                get: { store.fullscreenIntentEnabled },
                set: store.setFullscreenIntentEnabled
            )
        )
    }

    @ViewBuilder
    private var taskbarControls: some View {
        Group {
            WindowPreviewSettingsRow(store: store)
            Picker(
                "Taskbar alignment",
                selection: binding(get: { store.taskbarAlignment }, set: store.setTaskbarAlignment)
            ) {
                Text("Left").tag(TaskbarAlignment.left)
                Text("Center").tag(TaskbarAlignment.center)
            }
            HStack {
                Text("Taskbar Size")
                Spacer()
                Slider(
                    value: Binding(
                        get: { Double(store.dockPanelHeight.points) },
                        set: { coordinator.setTaskbarHeight(DockPanelHeight(clamping: $0), token: heightToken) }
                    ),
                    in: Double(DockPanelHeight.minimum)...Double(DockPanelHeight.maximum),
                    step: 1,
                    onEditingChanged: { editing in
                        if editing {
                            heightToken = coordinator.beginTaskbarHeightEditing()
                        } else {
                            coordinator.endTaskbarHeightEditing(token: heightToken)
                            heightToken = nil
                        }
                    }
                ).frame(width: 130).accessibilityLabel(Text("Taskbar Size"))
                Text(verbatim: "\(Int(store.dockPanelHeight.points)) pt").monospacedDigit()
            }
            IntegerSettingRow(
                title: String(localized: "Taskbar transparency"),
                value: store.taskbarTransparency,
                bounds: 0...100,
                unit: "%",
                set: store.setTaskbarTransparency
            )
            Toggle(
                "Use glass backgrounds",
                isOn: binding(get: { store.usesGlassBackground }, set: store.setUsesGlassBackground)
            )
            Picker(
                "Combine taskbar buttons",
                selection: binding(get: { store.taskbarCombineMode }, set: store.setTaskbarCombineMode)
            ) {
                Text("Always combine").tag(TaskbarCombineMode.always)
                Text("When the taskbar is full").tag(TaskbarCombineMode.whenFull)
                Text("Never combine").tag(TaskbarCombineMode.never)
            }
            Toggle(
                "Keep windows from the same app together",
                isOn: binding(get: { store.groupTasksByApp }, set: store.setGroupTasksByApp)
            )
            .disabled(store.taskbarCombineMode == .always)
            Toggle(
                "Show task titles",
                isOn: binding(
                    get: { store.taskbarCombineMode != .always && store.showsTaskTitles },
                    set: store.setShowsTaskTitles
                )
            )
            .disabled(store.taskbarCombineMode == .always)
            windowLabelWidthControls
                .disabled(store.taskbarCombineMode == .always || !store.showsTaskTitles)
            IntegerSettingRow(
                title: String(localized: "Title font size"),
                value: store.titleFontSize,
                bounds: 10...16,
                unit: "pt",
                set: store.setTitleFontSize
            )
            .disabled(store.taskbarCombineMode == .always || !store.showsTaskTitles)
            Toggle(
                "Mark minimized and hidden windows",
                isOn: binding(get: { store.marksWindowState }, set: store.setMarksWindowState)
            )
        }
        Picker(
            "Windows to show",
            selection: binding(get: { store.taskbarDesktopScope }, set: store.setTaskbarDesktopScope)
        ) {
            ForEach(TaskbarDesktopScope.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        Picker(
            "When tasks don’t fit",
            selection: binding(get: { store.taskbarOverflowMode }, set: store.setTaskbarOverflowMode)
        ) {
            ForEach(TaskbarOverflowMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .onDisappear {
            coordinator.endTaskbarHeightEditing(token: heightToken)
            heightToken = nil
        }
    }

    private var windowLabelWidthControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Task width")
                Spacer(minLength: 8)
                Button("Reset") { coordinator.setWindowLabelWidth(.default) }
                    .controlSize(.small)
                    .disabled(store.windowLabelWidth == .default)
            }
            HStack(spacing: 8) {
                Text("Narrow").font(.caption).fixedSize()
                WindowLabelWidthSlider(width: store.windowLabelWidth, coordinator: coordinator)
                    .frame(minWidth: 80, maxWidth: .infinity)
                    .frame(height: 26)
                Text("Wide").font(.caption).fixedSize()
            }
        }
    }

    private var fullscreenIntentNote: String {
        String(
            localized:
                "To keep the taskbar from flashing when you switch into full screen, Taskbar has to hide it before your input reaches the app. It therefore watches global left-clicks, key presses and trackpad gestures, and recognizes only four of them: the window’s green button, Control-Command-F, Control-Left/Right arrow, and a three-finger horizontal swipe. What you type is never recorded, logged, or sent anywhere. Turning this off disables the watching completely."
        )
    }

    @ViewBuilder
    private var aboutPane: some View {
        if #available(macOS 13.0, *) {
            systemForm {
                aboutVersionRow
                autoUpdateToggle
                autoDownloadToggle
            }
            .padding(.bottom, Self.afterFormMargin)
        } else {
            settingsPane {
                aboutVersionRow
                autoUpdateToggle
                autoDownloadToggle
            }
            .padding(Self.paneMargin)
        }
    }

    @ViewBuilder
    private var diagnosticsPane: some View {
        if #available(macOS 13.0, *) {
            systemForm { diagnosticsControls }
                .padding(.bottom, Self.afterFormMargin)
        } else {
            settingsPane { diagnosticsControls }
                .padding(Self.paneMargin)
        }
    }

    @ViewBuilder
    private var diagnosticsControls: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Diagnostic Report")
            Text(
                "The windows, permissions and settings Taskbar currently sees. Your home directory is shown as ~."
            )
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        diagnosticsTitlesToggle
        Toggle(
            "Share diagnostic summaries",
            isOn: Binding(get: { telemetry.isEnabled }, set: telemetry.setEnabled)
        )
        .disabled(!telemetry.isAvailable && !telemetry.isEnabled)
        Text(
            "Send counts of important problems and selected settings to PostHog. Window titles, app names, search terms, and paths are excluded."
        )
        .font(.caption).foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        VStack(alignment: .leading, spacing: 8) {
            diagnosticsReportBox
            diagnosticsActionRow
        }
        .onAppear {
            if diagnostics.report == nil { refreshDiagnostics() }
        }
        recentIssuesSection
    }

    private var recentIssuesSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            if diagnostics.issueRows.isEmpty {
                Text("Event Log")
                Text(
                    telemetry.isEnabled
                        ? String(localized: "Taskbar hasn't noticed anything unusual in the last two weeks.")
                        : String(
                            localized:
                                "Automatic problem recording is off. You can still collect and copy a diagnostic report."
                        )
                )
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                Text("Only problems Taskbar can notice by itself are listed here.")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                DisclosureGroup(isExpanded: $diagnostics.issuesExpanded) {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(Array(diagnostics.issueRows.prefix(20).enumerated()), id: \.offset) { _, entry in
                            issueRow(entry)
                        }
                        if diagnostics.issueRows.count > 20 {
                            Text(
                                String(
                                    format: String(localized: "%d more — Copy Report includes all of them."),
                                    diagnostics.issueRows.count - 20
                                )
                            )
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, 4)
                } label: {
                    HStack {
                        Text("Event Log")
                        Spacer()
                        Text(String(format: String(localized: "%d in the last two weeks"), diagnostics.issueRows.count))
                            .foregroundStyle(.secondary)
                    }
                }
            }
            Text(
                "Problems Taskbar doesn't notice itself, such as an extra cell, won't appear here. If you see one, click Copy Report while it's still on screen."
            )
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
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

    private func issueRowText(_ entry: IssueLogEntry) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return [
            formatter.string(from: entry.ts), AppDisplayNameResolver.displayName(for: entry.bundleID),
            entry.kind.sentence, String(format: String(localized: "%d times"), entry.count),
        ].joined(separator: " · ")
    }

    /// The report box keeps one height whether empty, collecting or full: content that grows
    /// after the window opens does not resize it, so a box sized to its text would be clipped.
    private static let diagnosticsReportHeight: CGFloat = 200

    private var diagnosticsActionRow: some View {
        HStack(spacing: 12) {
            Text(diagnosticsStatusText)
                .font(.caption).foregroundStyle(.secondary)
            Button("Collect Again", action: refreshDiagnostics)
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
            return String(localized: "Collecting…")
        }
        let time = DateFormatter.localizedString(from: collectedAt, dateStyle: .none, timeStyle: .short)
        return String(format: String(localized: "Collected at %@"), time)
    }

    private func refreshDiagnostics() {
        diagnostics.collect(using: collectDiagnostics)
    }

    private func copyDiagnostics() {
        guard let report = diagnostics.report else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        diagnostics.markCopied()
    }

    // 登录时启动 2026-08-24 当天两度搬家：随去重进过设置窗口，owner 复议后定为
    // **只在状态栏菜单（第一项）**。这里不再放它，也不再需要 didBecomeActive 刷新。

    /// 界面语言（2026-08-24 加，2026-09-01 由三档收成两档、删掉「跟随系统」，见 `Docs/27`）。
    /// 写**应用自己域**的 `AppleLanguages`（与 macOS 13+ 逐 App 语言同一个键），重启生效。
    /// 앱 영구 도메인만 읽어 시스템에서 상속한 언어와 직접 선택한 언어 구분.
    ///
    /// ⚠️ 没设过语言的人键是不存在的，此时选单显示的是**推断值**（当前实际加载的那份
    /// `.lproj`）。**这条读取路径绝不许回写**：一回写就等于替所有从没选过的用户把语言钉死。
    private var languagePicker: some View {
        Picker(
            String(localized: "Language"),
            selection: Binding(
                get: { Self.currentLanguageOption() },
                set: { applyLanguage($0) }
            )
        ) {
            ForEach(AppLanguageOption.allCases, id: \.self) { option in
                Text(option.displayName).tag(option)
            }
        }
        .pickerStyle(.menu)
    }

    private static func currentLanguageOption() -> AppLanguageOption {
        let value = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)?["AppleLanguages"] as? [String]
        }
        return AppLanguageOption.current(
            appDomainValue: value,
            // 真正加载的那份 .lproj——比推断系统语言准：用户在系统设置里给Taskbar单独设了
            // 第三种语言时界面实际回落英文，这里就答 English。
            effectiveLocalization: Bundle.main.preferredLocalizations.first ?? "en"
        )
    }

    /// 选中的档**一律写键**，哪怕点的就是当前显示的那一档——那一档可能只是推断值（键不存在），
    /// 用户点它的意思是「固定成这个」，不写就还在跟着系统跑。但界面语言没真的变时**不弹重启提示**：
    /// 什么都没变还要人重启是打扰。
    private func applyLanguage(_ option: AppLanguageOption) {
        let previous = Self.currentLanguageOption()
        UserDefaults.standard.set(option.appleLanguagesValue, forKey: "AppleLanguages")
        guard option != previous else { return }
        presentedAlert = SettingsAlert(
            title: String(localized: "Language"),
            message: String(localized: "The language change takes effect after Taskbar restarts."),
            actionTitle: String(localized: "Restart Taskbar"),
            action: { Self.relaunch() }
        )
    }

    /// 分离一个「睡半秒再 open」的壳进程后自退。新实例启动时旧的已退干净，
    /// `terminateOtherInstances()` 不会反杀谁。环境无需再清——本进程入口处
    /// `ProcessEnvironmentScrub.apply()` 已经清过，子进程继承的就是干净环境。
    private static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.5; /usr/bin/open \"$0\"", Bundle.main.bundleURL.path]
        try? process.run()
        NSApp.terminate(nil)
    }

    /// 显隐任务条快捷键：录制框 + 自定义过才出现的「恢复默认」。行高恒定
    ///（录制态只换文案不换尺寸，按钮出现在同一行内），所以不用给
    /// `SettingsWindowController.sessionSubscriptions` 加 sink。
    @ViewBuilder
    private var hotKeyControls: some View {
        HStack(spacing: 10) {
            if store.edgeToggleShortcut != nil {
                Button("Reset to Default") { applyShortcut(nil) }
            }
            HotKeyRecorder(
                currentGlyphs: store.edgeToggleShortcut?.glyphs
                    ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs,
                onRecord: { applyShortcut($0) },
                onRejectKey: {
                    presentedAlert = SettingsAlert(
                        title: String(localized: "Can’t Use This Shortcut"),
                        message: String(localized: "This key can’t be used as the shortcut key.")
                    )
                },
                onRecordingChange: coordinator.setHotKeyRecording
            )
            .fixedSize()
        }
    }

    @ViewBuilder
    private var startMenuHotKeyControls: some View {
        HStack(spacing: 10) {
            if store.startMenuShortcut != nil {
                Button("Remove Shortcut") { applyStartMenuShortcut(nil) }
            }
            HotKeyRecorder(
                currentGlyphs: store.startMenuShortcut?.glyphs
                    ?? String(localized: "Not set"),
                onRecord: { applyStartMenuShortcut($0) },
                onRejectKey: {
                    presentedAlert = SettingsAlert(
                        title: String(localized: "Can’t Use This Shortcut"),
                        message: String(localized: "This key can’t be used as the shortcut key.")
                    )
                },
                onRecordingChange: coordinator.setHotKeyRecording
            )
            .fixedSize()
        }
    }

    /// App-wide appearance (`AppearanceMode`). The third option is `System`, never `Auto`:
    /// macOS's Auto switches by time of day, this one follows whatever macOS is showing.
    private var appearanceCards: some View {
        AppearanceModeCards(selection: store.appearanceMode, onSelect: store.setAppearanceMode)
    }

    @ViewBuilder
    private var startMenuLayoutControls: some View {
        StartIconPicker(store: store)
        IntegerSettingRow(
            title: String(localized: "Start menu scale"),
            value: store.startMenuScale,
            bounds: 70...150,
            unit: "%",
            set: store.setStartMenuScale
        )
        IntegerSettingRow(
            title: String(localized: "Start menu font size"),
            value: store.startMenuFontSize,
            bounds: 10...18,
            unit: "pt",
            set: store.setStartMenuFontSize
        )
        IntegerSettingRow(
            title: String(localized: "Pinned columns"),
            value: store.startMenuColumns,
            bounds: 3...6,
            set: store.setStartMenuColumns
        )
        Toggle("Lock Section Sizes", isOn: startMenuPreference(\.locked))
            .help(String(localized: "Turn off to resize Start menu sections by dragging their dividers."))
        Button("Reset Section Sizes") {
            var value = store.startMenuPreferences
            value.listFraction = 0.4
            value.pinsFraction = 0.65
            store.setStartMenuPreferences(value)
        }.disabled(store.startMenuPreferences.listFraction == 0.4 && store.startMenuPreferences.pinsFraction == 0.65)
        Toggle("Show pinned apps", isOn: startMenuPreference(\.showsPins))
        Toggle("Show all apps", isOn: startMenuPreference(\.showsAllApps))
        if store.theme == .windows11 {
            Picker("Recent Items", selection: startMenuPreference(\.recentSource)) {
                ForEach(StartMenuRecentSource.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.disabled(!store.showRecentApps)
            Picker("All Apps View", selection: startMenuPreference(\.catalogView)) {
                ForEach(StartMenuCatalogView.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }.disabled(!store.startMenuPreferences.showsAllApps)
        }
        if store.theme == .windows10 {
            Toggle(
                "Show frequently used apps",
                isOn: binding(get: { store.showFrequentApps }, set: store.setShowFrequentApps)
            )
        }
    }

    private func startMenuPreference<Value>(_ path: WritableKeyPath<StartMenuPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { store.startMenuPreferences[keyPath: path] },
            set: { value in
                var preferences = store.startMenuPreferences
                preferences[keyPath: path] = value
                store.setStartMenuPreferences(preferences)
            }
        )
    }

    private var showRecentAppsToggle: some View {
        Toggle(
            store.theme == .windows11 ? String(localized: "Show recent items") : String(localized: "Show recent apps"),
            isOn: binding(get: { store.showRecentApps }, set: store.setShowRecentApps)
        )
    }

    private var recentAppLimitPicker: some View {
        Picker("Recent item limit", selection: binding(get: { store.recentAppLimit }, set: store.setRecentAppLimit)) {
            ForEach(1...10, id: \.self) { count in
                Text(verbatim: String(count)).tag(count)
            }
        }
        .disabled(!store.showRecentApps)
    }

    private var recordAppUsageToggle: some View {
        Toggle("Record app usage", isOn: binding(get: { store.recordsAppUsage }, set: store.setRecordsAppUsage))
            .help(
                String(
                    localized:
                        "Record recent and frequent apps while Taskbar is running. Turning this off keeps existing history."
                )
            )
    }

    private var clearAppHistoryRow: some View {
        HStack {
            Text("Recent and frequent apps")
            Spacer()
            Button("Clear History", role: .destructive) { confirmsHistoryDeletion = true }
                .alert("Clear App History?", isPresented: $confirmsHistoryDeletion) {
                    Button("Cancel", role: .cancel) {}
                    Button("Clear History", role: .destructive) { coordinator.clearAppHistory() }
                } message: {
                    Text(
                        "Recent and frequent app history will be deleted. Pinned apps and files are kept. Recording continues if enabled."
                    )
                }
        }
    }

    private var showMenuBarIconToggle: some View {
        Toggle("Show menu bar icon", isOn: binding(get: { store.showMenuBarIcon }, set: store.setShowMenuBarIcon))
            .help(
                String(
                    localized:
                        "Hiding the icon keeps the app running. Right-click the Start button or reopen Taskbar to access settings."
                )
            )
    }

    private var showsBadgesToggle: some View {
        Toggle("Show app badges", isOn: binding(get: { store.showsBadges }, set: store.setShowsBadges))
    }

    private var badgeAttentionToggle: some View {
        Toggle(
            "Highlight apps when badges appear or increase",
            isOn: binding(get: { store.badgeAttentionEnabled }, set: store.setBadgeAttentionEnabled)
        )
    }

    /// 重开首次引导（那扇写系统 Dock 推荐设置的窗）。2026-09-01 从状态栏菜单搬来
    /// （owner 拍板）：它是"打开另一个界面"的入口，不是随手切的开关。
    /// 放「通用」页分组框下面——框里是设置，它是入口。
    ///
    /// ⚠️ 闭包直通 `AppDelegate.showWelcomeWindow()`，**绝不能改成走
    /// `presentWelcomeGuideIfNeeded()`、也不能靠删 `hasSeenWelcome`**：那条决策函数对
    /// 「系统 Dock 已自动隐藏」的存量用户恰好会跳过并把键写回，而存量用户正是这个入口的全部受众。
    private var welcomeGuideButton: some View {
        Button("Show Setup Guide Again") { onShowWelcomeGuide() }
            .disabled(!store.isEnabled)
    }

    private func applyShortcut(_ stored: StoredHotKeyShortcut?) {
        if case .failure(let error) = coordinator.applyEdgeToggleShortcut(stored) {
            presentedAlert = SettingsAlert(
                hotKeyError: error,
                attemptedGlyphs: stored?.glyphs ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs
            )
        }
    }

    private func applyStartMenuShortcut(_ stored: StoredHotKeyShortcut?) {
        if case .failure(let error) = coordinator.applyStartMenuShortcut(stored) {
            presentedAlert = SettingsAlert(hotKeyError: error, attemptedGlyphs: stored?.glyphs ?? "")
        }
    }

    private var aboutVersionRow: some View {
        HStack(spacing: 12) {
            if let versionTitle = coordinator.versionTitle {
                Text(versionTitle)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private var autoUpdateToggle: some View {
        // 自动检查默认是开的（`SUEnableAutomaticChecks`）。**必须给关的入口**：
        // 一个用户关不掉的后台定期联网检查，比多一个勾选项糟糕得多。
        // 真值在 Sparkle 那边，这里不做镜像。
        Toggle(
            "Check for updates automatically",
            isOn: Binding(
                get: { coordinator.automaticallyChecksForUpdates },
                set: { coordinator.automaticallyChecksForUpdates = $0 }
            )
        )
    }

    /// Off → back to asking before each download. Sparkle downloads only on automatic checks, so the
    /// box is greyed out while those are off. 「并安装」 is in the label because a downloaded update
    /// always installs when the app quits.
    private var autoDownloadToggle: some View {
        Toggle(
            "Download and install updates automatically",
            isOn: Binding(
                get: { coordinator.automaticallyDownloadsUpdates },
                set: { coordinator.automaticallyDownloadsUpdates = $0 }
            )
        )
        .disabled(!coordinator.automaticallyChecksForUpdates)
    }

    private var diagnosticsTitlesToggle: some View {
        Toggle(
            "Include Window Titles",
            isOn: Binding(
                get: { diagnostics.includesTitles },
                set: {
                    diagnostics.setIncludesTitles($0)
                    refreshDiagnostics()
                }
            )
        )
    }

    private var diagnosticsReportBox: some View {
        DiagnosticsReportTextView(text: diagnostics.report ?? "")
            .frame(height: Self.diagnosticsReportHeight)
            .overlay {
                if diagnostics.isCollecting {
                    ProgressView().controlSize(.small)
                }
            }
    }

    /// 一页的行容器。分区标题随 2026-08-24 分页取消（窗口标题承担），只剩统一行距。
    ///
    /// 行距 20 是和 `settingRow` 的 3 配对的：**20 : 3 的对比**才让「一行设置 + 它下面那句
    /// 灰色说明」读成一个整体。原先是 12 : 3，四段文字糊成一片（owner 2026-09-01）。
    private func settingsPane<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// macOS 12 stand-in for a grouped form's titled `Section`: the title sits above its box.
    private func settingsSection<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)
                .padding(.leading, 4)
            content()
        }
    }

    /// macOS 12 stand-in for the grouped form's box: rows stacked edge to edge, a `Divider()`
    /// between them.
    private func settingsGroup<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .padding(.horizontal, 14)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(Color.primary.opacity(0.04))
        )
    }

    /// One row of a `settingsGroup`: label leading, control(s) pushed to the trailing edge.
    private func groupRow<Label: View, Control: View>(
        @ViewBuilder label: () -> Label,
        @ViewBuilder control: () -> Control
    ) -> some View {
        HStack(spacing: 10) {
            label()
            Spacer(minLength: 12)
            control()
        }
        .padding(.vertical, 11)
        .contentShape(Rectangle())
    }

    /// 开关 + 一行灰色说明。说明是给「不知道这个开关在干嘛」的人看的，
    /// 菜单里塞不下，设置窗口有的是地方。
    private func settingRow<Content: View>(
        note: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            content()
            Text(note)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func binding<Value>(
        get: @escaping () -> Value,
        set: @escaping (Value) -> Void
    ) -> Binding<Value> {
        Binding(get: get, set: set)
    }
}

/// The three `AppearanceMode` choices as plain cards: a symbol over the name, the chosen one
/// tinted and ringed in the accent colour.
private struct AppearanceModeCards: View {
    let selection: AppearanceMode
    let onSelect: (AppearanceMode) -> Void

    var body: some View {
        HStack(spacing: 8) {
            ForEach(AppearanceMode.allCases, id: \.self) { mode in
                let isSelected = mode == selection
                Button {
                    onSelect(mode)
                } label: {
                    VStack(spacing: 5) {
                        Image(systemName: Self.symbolName(for: mode))
                            .font(.system(size: 16))
                            .foregroundColor(isSelected ? .accentColor : .secondary)
                            .frame(height: 18)
                        Text(mode.displayName)
                            .font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .frame(minWidth: 76, minHeight: 52)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(Color.accentColor, lineWidth: 1.5)
                            .opacity(isSelected ? 1 : 0)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }

    private static func symbolName(for mode: AppearanceMode) -> String {
        switch mode {
        case .system: return "circle.lefthalf.filled"
        case .light: return "sun.max"
        case .dark: return "moon"
        }
    }
}

struct SettingsAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    /// 可选的第二个按钮（如语言切换的「立即重启」）。为 nil 时只有「好」。
    let actionTitle: String?
    let action: (() -> Void)?

    init(title: String, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    /// 改键失败 → 一句能行动的人话。拒绝理由逐条给（每条的下一步动作不同）；
    /// 注册失败只有一种真实成因（组合被别的应用独占注册）。
    init(hotKeyError: HotKeyChangeError, attemptedGlyphs: String) {
        switch hotKeyError {
        case .rejected(.missingPrimaryModifier):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(localized: "Use at least one of Command, Control or Option.")
            )
        case .rejected(.unreliableModifiers):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(localized: "Option alone or Option-Shift is unreliable on macOS 15.")
            )
        case .rejected(.reservedBySystem):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(
                    localized:
                        "This combination belongs to macOS (⌥⌘D shows/hides the Dock; Control-Option is VoiceOver’s)."
                )
            )
        case .rejected(.forbiddenKey):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(localized: "Escape and Delete can’t be the key.")
            )
        case .conflictsWithTaskbarAction:
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(localized: "This shortcut is already used by another Taskbar action.")
            )
        case .registrationFailed:
            self.init(
                title: String(localized: "Couldn’t Register the Shortcut"),
                message: String(
                    format: String(
                        localized: "%@ is already taken by another app. The previous shortcut stays active."
                    ),
                    attemptedGlyphs
                )
            )
        }
    }
}

// App-only half of `DiagnosticReport`: the pure struct is also compiled into the test target,
// which has neither the glass bridge nor the panels.
extension DiagnosticReport {
    /// Main thread, from a user action only — the variant read-back builds throwaway windows,
    /// which must not happen inside a SwiftUI update.
    static func collect(appVersion: String?) -> DiagnosticReport {
        let workspace = NSWorkspace.shared
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return DiagnosticReport(
            appVersion: appVersion,
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: hardwareModel(),
            language: Bundle.main.preferredLocalizations.first ?? "en",
            appearance: "\(isDark ? "dark" : "light") (\(NSApp.appearance == nil ? "follows system" : "fixed"))",
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            displays: NSScreen.screens.map {
                "\(Int($0.frame.width))x\(Int($0.frame.height))@\(Int($0.backingScaleFactor))x"
            },
            glassPath: "standard visual effect",
            glassComposite: "single panel",
            glassRefresh: "not used",
            glassTint: nil,
            glassVariants: [],
            glassPanels: []
        )
    }

    private static func hardwareModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}

/// Read-only, selectable report text. AppKit rather than a SwiftUI `Text`: a busy machine's
/// report runs to hundreds of lines, which a SwiftUI text view scrolls and selects poorly.
private struct DiagnosticsReportTextView: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        // The factory sizes the document to its content and starts at the top; a hand-built
        // NSTextView in a scroll view opens scrolled one line down.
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

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView, textView.string != text else { return }
        textView.string = text
        textView.scrollToBeginningOfDocument(nil)
    }
}

struct IntegerSettingRow: View {
    let title: String
    let value: Int
    let bounds: ClosedRange<Int>
    var unit = ""
    let set: (Int) -> Void

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Slider(
                value: Binding(get: { Double(value) }, set: { set(Int($0.rounded())) }),
                in: Double(bounds.lowerBound)...Double(bounds.upperBound),
                step: 1
            )
            .frame(width: 130)
            .accessibilityLabel(Text(title))
            Text(verbatim: unit.isEmpty ? "\(value)" : "\(value) \(unit)")
                .monospacedDigit()
                .frame(minWidth: 56, alignment: .trailing)
        }
    }
}

private struct WindowPreviewSettingsRow: View {
    @ObservedObject var store: AppSettingsStore
    @State private var hasScreenRecordingAccess = false
    @State private var hasRequestedAccess = false
    @State private var showsSettingsInstructions = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(
                "Show window previews",
                isOn: Binding(get: { store.windowPreviewsEnabled }, set: store.setWindowPreviewsEnabled)
            )
            .help(previewHelp)
            if #available(macOS 14.0, *), store.windowPreviewsEnabled {
                if hasScreenRecordingAccess {
                    Label("Screen recording access is allowed.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Allow screen recording to show window thumbnails.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        if !hasRequestedAccess {
                            Button("Allow Screen Recording…", action: requestScreenRecordingAccess)
                        }
                        Button("Open System Settings", action: openScreenRecordingSettings)
                    }
                    if hasRequestedAccess {
                        Text("Enable Taskbar in System Settings to use window previews.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("After allowing access, quit and reopen Taskbar if previews are still unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if showsSettingsInstructions {
                        Text("Open System Settings and go to Privacy & Security > Screen Recording.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear(perform: refreshScreenRecordingAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshScreenRecordingAccess()
        }
    }

    private var previewHelp: String {
        if #available(macOS 14.0, *) {
            return String(localized: "Show a preview when you hover over a window’s taskbar button.")
        }
        return String(
            localized:
                "Thumbnails require macOS 14 or later. This Mac shows the app icon, title, and close button instead."
        )
    }

    private func refreshScreenRecordingAccess() {
        guard #available(macOS 14.0, *) else { return }
        hasScreenRecordingAccess = WindowPreviewCapture.isPermitted
    }

    /// 권한 요청은 이 버튼에서만 실행하며 토글·화면 진입·호버에서는 요청하지 않음.
    private func requestScreenRecordingAccess() {
        hasRequestedAccess = true
        if !WindowPreviewCapture.isPermitted { _ = CGRequestScreenCaptureAccess() }
        refreshScreenRecordingAccess()
    }

    private func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        showsSettingsInstructions = !NSWorkspace.shared.open(url)
    }
}
