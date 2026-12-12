import AppKit
import SwiftUI

struct GeneralSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var session: SettingsTabState
    // 외부 설정 갱신이 카드 선택을 해제해도 열린 확인창의 대상은 유지.
    @State private var confirmingTheme: TaskbarTheme?
    @State private var presentedAlert: SettingsAlert?
    @State private var hoveredTheme: TaskbarTheme?
    @State private var languageOption = Self.currentLanguageOption()
    /// 실행 중 프로세스에 적용된 언어. 저장한 선택과 다르면 재실행 안내 표시.
    private static let launchLanguageOption = AppLanguageOption.current(
        appDomainValue: nil,
        effectiveLocalization: Bundle.main.preferredLocalizations.first ?? "en"
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            presets
            SettingsSection(title: String(localized: "Language and Appearance")) {
                languageRow
                SettingsDivider()
                SettingsRow(title: String(localized: "Appearance")) {
                    Picker(
                        String(localized: "Appearance"),
                        selection: Binding(get: { store.appearanceMode }, set: store.setAppearanceMode)
                    ) {
                        ForEach(AppearanceMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Use glass backgrounds"),
                    detail: String(localized: "Applies to the taskbar, Start menu, and previews."),
                    isOn: Binding(get: { store.usesGlassBackground }, set: store.setUsesGlassBackground)
                )
            }
            SettingsSection(title: String(localized: "Startup and Menu Bar")) {
                loginRow
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Show menu bar icon"),
                    detail: String(
                        localized:
                            "If the icon is hidden, right-click Start or reopen Taskbar to access settings."
                    ),
                    isOn: Binding(get: { store.showMenuBarIcon }, set: store.setShowMenuBarIcon)
                )
            }
            ConfigurationFileControls(coordinator: coordinator)
        }
        .task { _ = await coordinator.refreshLaunchAtLoginState() }
        // 구성 파일 불러오기로 바뀐 언어도 선택 표시와 재실행 안내에 반영.
        .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
            languageOption = Self.currentLanguageOption()
        }
        .sheet(item: $confirmingTheme) { theme in
            PresetConfirmationView(store: store, theme: theme) {
                confirmingTheme = nil
            } apply: {
                confirmingTheme = nil
                if case .failure(let error) = coordinator.applyTheme(theme) {
                    presentedAlert = SettingsAlert(
                        hotKeyError: error,
                        attemptedGlyphs: GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs
                    )
                } else {
                    session.pendingTheme = nil
                }
            }
        }
        .alert(item: $presentedAlert) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text("OK")))
        }
    }

    private var presets: some View {
        SettingsSection(title: String(localized: "Base Configuration")) {
            HStack(spacing: 10) {
                ForEach(TaskbarTheme.allCases, id: \.self) { theme in presetCard(theme) }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            SettingsDivider()
            HStack(spacing: 12) {
                currentConfigurationText.font(.system(size: 11.5)).foregroundColor(SettingsPalette.ink3)
                Spacer(minLength: 0)
                Button("Apply Configuration…") { confirmingTheme = session.pendingTheme }
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
                    .disabled(
                        session.pendingTheme == nil || (session.pendingTheme == store.theme && !store.isThemeCustomized)
                    )
            }
            .padding(.horizontal, 16).padding(.vertical, 10)
            .background(SettingsPalette.subtle)
        }
    }

    private func presetCard(_ theme: TaskbarTheme) -> some View {
        let selected =
            session.pendingTheme == theme
            || (session.pendingTheme == nil && !store.isThemeCustomized && store.theme == theme)
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        return Button {
            session.pendingTheme = theme
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                PresetIllustration(theme: theme).frame(height: 36).padding(.bottom, 10)
                HStack(spacing: 6) {
                    Text(theme.displayName).font(.system(size: 12.5, weight: .semibold)).lineLimit(1)
                    Spacer(minLength: 0)
                    PresetRadio(selected: selected)
                }
                Text(theme.settingsSummary).font(.system(size: 11)).foregroundColor(SettingsPalette.ink3)
                    .lineLimit(1).padding(.top, 3)
            }
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(shape.fill(selected ? SettingsPalette.card : SettingsPalette.content))
            .overlay(
                shape.strokeBorder(
                    selected
                        ? SettingsPalette.ink
                        : hoveredTheme == theme ? SettingsPalette.borderStrong : SettingsPalette.hairline,
                    lineWidth: 1.5
                )
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredTheme = theme
            } else if hoveredTheme == theme {
                hoveredTheme = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// 현재 구성 문구에서 구성 이름만 굵게 표시.
    private var currentConfigurationText: Text {
        let name = store.configurationTitle
        var text = AttributedString(String(format: String(localized: "Current configuration: %@"), name))
        if let range = text.range(of: name, options: .backwards) {
            text[range].font = .system(size: 11.5, weight: .semibold)
            text[range].foregroundColor = SettingsPalette.ink
        }
        return Text(text)
    }

    private var loginRow: some View {
        let login = LaunchAtLoginMenuPresentation(state: coordinator.launchAtLoginState)
        return SettingsRow(title: login.title) {
            if login.showsSettingsItem {
                Button("Open Login Items Settings…", action: coordinator.openLoginItemsSettings)
                    .buttonStyle(SettingsButtonStyle(small: true))
            }
            SettingsSwitch(
                title: login.title,
                isOn: Binding(
                    get: { login.isChecked },
                    set: { enabled in
                        if case .failure(let error) = coordinator.setLaunchAtLogin(enabled) {
                            presentedAlert = SettingsAlert(
                                title: String(localized: "Couldn’t Change Open at Login"),
                                message: error.localizedDescription
                            )
                        }
                    }
                )
            )
        }
        .disabled(!login.isEnabled)
    }

    private var languageRow: some View {
        let needsRestart = languageOption != Self.launchLanguageOption
        return SettingsRow(
            title: String(localized: "Language"),
            detail: needsRestart ? String(localized: "The language change takes effect after Taskbar restarts.") : nil,
            detailColor: SettingsPalette.warn
        ) {
            if needsRestart {
                Button("Restart Taskbar", action: relaunch).buttonStyle(SettingsButtonStyle(small: true))
            }
            Picker(
                String(localized: "Language"),
                selection: Binding(get: { languageOption }, set: { applyLanguage($0) })
            ) {
                ForEach(AppLanguageOption.allCases, id: \.self) { option in
                    Text(option.displayName).tag(option)
                }
            }
            .pickerStyle(.menu).labelsHidden()
        }
    }

    /// 앱 전용 언어 설정과 현재 번들의 유효 언어를 함께 사용해 선택 상태 결정.
    private static func currentLanguageOption() -> AppLanguageOption {
        let value = Bundle.main.bundleIdentifier.flatMap {
            UserDefaults.standard.persistentDomain(forName: $0)?["AppleLanguages"] as? [String]
        }
        return AppLanguageOption.current(
            appDomainValue: value,
            effectiveLocalization: Bundle.main.preferredLocalizations.first ?? "en"
        )
    }

    /// 선택한 언어를 저장. 재실행 안내는 실행 중인 언어와 비교해 행에 표시.
    private func applyLanguage(_ option: AppLanguageOption) {
        UserDefaults.standard.set(option.appleLanguagesValue, forKey: "AppleLanguages")
        languageOption = Self.currentLanguageOption()
    }

    /// 기존 프로세스의 창·Dock 복원과 종료가 끝난 뒤 현재 앱 번들을 다시 실행.
    private func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 창과 Dock 복원이 끝나 이전 프로세스가 종료된 뒤 새 인스턴스를 열어야 함.
        process.arguments = [
            "-c",
            #"while kill -0 "$1" 2>/dev/null; do /bin/sleep 0.1; done; exec /usr/bin/open "$2""#,
            "taskbar-relaunch",
            String(ProcessInfo.processInfo.processIdentifier),
            Bundle.main.bundleURL.path,
        ]
        do {
            try process.run()
            NSApp.terminate(nil)
        } catch {
            presentedAlert = SettingsAlert(
                title: String(localized: "Restart Failed"),
                message: error.localizedDescription
            )
        }
    }

}

/// 작업표시줄의 정렬과 버튼 수로 구성 차이를 보여 주는 축소 그림.
private struct PresetIllustration: View {
    let theme: TaskbarTheme

    var body: some View {
        ZStack(alignment: .bottom) {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(SettingsPalette.subtle)
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(SettingsPalette.hairline))
            HStack(spacing: 3) {
                if theme == .windows11 { Spacer(minLength: 0) }
                ForEach(0..<(theme == .recommended ? 3 : 4), id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5).fill(SettingsPalette.sidebar.opacity(0.85))
                        .frame(width: 5, height: 5)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4).frame(height: 10)
            .background(RoundedRectangle(cornerRadius: 3).fill(SettingsPalette.ink.opacity(0.85)))
            .padding(4)
        }
    }
}

private struct PresetRadio: View {
    let selected: Bool

    var body: some View {
        ZStack {
            Circle().fill(selected ? SettingsPalette.ink : Color.clear)
            Circle().strokeBorder(selected ? SettingsPalette.ink : SettingsPalette.borderStrong, lineWidth: 1.5)
            if selected { Circle().fill(SettingsPalette.sidebar).frame(width: 5, height: 5) }
        }
        .frame(width: 14, height: 14)
    }
}

extension AppSettingsStore {
    /// 사용자 설정에도 원래 구성을 함께 표시.
    var configurationTitle: String {
        isThemeCustomized
            ? String(format: String(localized: "%@ · Customized"), theme.displayName) : theme.displayName
    }
}

extension TaskbarTheme {
    var settingsSummary: String {
        switch self {
        case .recommended: return String(localized: "Main display · Previews off")
        case .windows10: return String(localized: "Left aligned · 30 pt")
        case .windows11: return String(localized: "Centered · 40 pt")
        }
    }

    var resetConfirmationTitle: String { String(format: String(localized: "Apply %@ theme defaults?"), displayName) }
    var resetConfirmationMessage: String {
        layoutDescription + "\n\n"
            + String(
                localized:
                    "Taskbar and Start menu appearance, behavior, shortcuts, and the recent app limit will return to this theme’s defaults. Your pinned apps and recent app history are kept."
            )
    }
}

/// 확인 전에는 설정을 쓰지 않고 실제 기본값과 현재값을 비교해 변경 내용 표시.
private struct PresetConfirmationView: View {
    @ObservedObject var store: AppSettingsStore
    let theme: TaskbarTheme
    let cancel: () -> Void
    let apply: () -> Void

    var body: some View {
        let defaults = TaskbarThemePreferences(theme: theme)
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 3) {
                Text(theme.resetConfirmationTitle).font(.system(size: 14, weight: .semibold))
                Text(
                    "This resets the taskbar, Start menu, display layout, appearance, and shortcuts. Pinned apps, language, app history, recording preferences, and system settings are kept."
                )
                .font(.system(size: 11.5)).foregroundColor(SettingsPalette.ink3)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 12)
            SettingsDivider()
            ScrollView {
                VStack(spacing: 0) {
                    row(
                        String(localized: "Start Button Icon"),
                        StartButtonIcon.title(for: store.startIcon),
                        StartButtonIcon.title(for: defaults.startIcon)
                    )
                    row(
                        String(localized: "Taskbar alignment"),
                        store.taskbarAlignment == .left ? String(localized: "Left") : String(localized: "Center"),
                        defaults.alignment == .left ? String(localized: "Left") : String(localized: "Center")
                    )
                    row(
                        String(localized: "Taskbar Size"),
                        "\(Int(store.dockPanelHeight.points)) pt",
                        "\(Int(defaults.height.points)) pt"
                    )
                    row(
                        String(localized: "Taskbar displays"),
                        displayTitle(store.taskbarScreenPlacement),
                        displayTitle(defaults.placement)
                    )
                    boolRow(String(localized: "Show window previews"), store.windowPreviewsEnabled, defaults.previews)
                    boolRow(String(localized: "Use glass backgrounds"), store.usesGlassBackground, defaults.glass)
                    boolRow(String(localized: "Show app badges"), store.showsBadges, defaults.badges)
                    boolRow(
                        String(localized: "Highlight apps when badges appear or increase"),
                        store.badgeAttentionEnabled,
                        defaults.badgeAttention
                    )
                    boolRow(
                        String(localized: "Show frequently used apps"),
                        store.showFrequentApps,
                        defaults.frequentApps
                    )
                    row(
                        String(localized: "Toggle auto-hide shortcut"),
                        store.edgeToggleShortcut?.glyphs ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs,
                        GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs
                    )
                    row(
                        String(localized: "Open Start menu"),
                        store.startMenuShortcut?.glyphs ?? String(localized: "Not set"),
                        String(localized: "Not set"),
                        isLast: true
                    )
                }
                .padding(.horizontal, 18).padding(.vertical, 14)
            }
            .frame(maxHeight: 300)
            SettingsDivider()
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                    .buttonStyle(SettingsButtonStyle())
                Button("Apply", action: apply).keyboardShortcut(.defaultAction)
                    .buttonStyle(SettingsButtonStyle(kind: .primary))
            }
            .padding(.horizontal, 18).padding(.vertical, 12)
            .background(SettingsPalette.subtle)
        }
        .font(.system(size: 11.5))
        .foregroundColor(SettingsPalette.ink)
        .frame(width: 440)
        .background(SettingsPalette.card)
    }

    private func displayTitle(_ placement: TaskbarScreenPlacement) -> String {
        TaskbarScreenMenuPresentation(
            placement: placement,
            buttonScope: nil,
            connectedScreens: DisplayIdentity.connectedScreenOptions()
        ).items.first(where: \.isChecked)?.title ?? String(localized: "Main display")
    }

    private func boolRow(_ title: String, _ before: Bool, _ after: Bool) -> some View {
        row(
            title,
            before ? String(localized: "On") : String(localized: "Off"),
            after ? String(localized: "On") : String(localized: "Off")
        )
    }

    /// 바뀌는 값은 이전 값과 화살표 뒤에 굵게 표시하고 같은 값은 흐리게 표시.
    private func row(_ title: String, _ before: String, _ after: String, isLast: Bool = false) -> some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text(title).fontWeight(.medium).foregroundColor(SettingsPalette.ink2)
                Spacer(minLength: 8)
                if before != after { Text(before + " →").foregroundColor(SettingsPalette.ink3) }
                Text(after).fontWeight(before == after ? .regular : .semibold)
                    .foregroundColor(before == after ? SettingsPalette.ink3 : SettingsPalette.ink)
            }
            .padding(.vertical, 7)
            if !isLast { SettingsDivider() }
        }
    }
}
