import AppKit
import SwiftUI

struct SettingsWindowView: View {
    static let contentWidth: CGFloat = 906
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var telemetry: TelemetryRecorder
    @ObservedObject var tabState: SettingsTabState
    @ObservedObject var diagnostics: DiagnosticsSession
    let collectDiagnostics: (Bool, @escaping (String) -> Void) -> Void
    let onShowDebugConsole: () -> Void
    let onExportDebugSnapshot: () -> Void
    @State private var presentedError: SettingsAlert?
    @State private var hoveredTab: SettingsTab?
    @State private var showsTabHelp = false

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Rectangle().fill(SettingsPalette.hairline).frame(width: 1)
            VStack(alignment: .leading, spacing: 0) {
                header
                SettingsDivider()
                ScrollView {
                    content.disabled(coordinator.isChangingActivation)
                        .padding(.horizontal, 28).padding(.top, 20).padding(.bottom, 32)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .id(tabState.selected)  // 다른 영역의 스크롤 위치를 이어받지 않도록 초기화.
            }
            .background(SettingsPalette.content)
        }
        // 신호등 버튼을 사이드바 위에 겹쳐 표시하도록 제목 막대 영역까지 사용.
        .ignoresSafeArea()
        .font(.system(size: 12.5))
        .foregroundColor(SettingsPalette.ink)
        .toggleStyle(.switch)
        .buttonStyle(SettingsButtonStyle())
        .onAppear {
            guard let error = StartupConfiguration.launchError else { return }
            StartupConfiguration.launchError = nil
            presentedError = SettingsAlert(
                title: String(localized: "Configuration Error"),
                message: String(
                    localized: "Couldn’t apply ~/.config/taskbar/settings.json. Existing settings were kept."
                )
                    + "\n\n" + error.localizedDescription
            )
        }
        .onReceive(store.objectWillChange) { tabState.pendingTheme = nil }
        .onChange(of: tabState.selected) { _ in
            coordinator.endLayoutEditing()
            showsTabHelp = false
        }
        .alert(item: $presentedError) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text("OK")))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable().frame(width: 28, height: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Taskbar").font(.system(size: 13.5, weight: .semibold)).lineLimit(1)
                    Text("Settings").font(.system(size: 10.5)).foregroundColor(SettingsPalette.ink3)
                }
            }
            .padding(.horizontal, 8).padding(.top, 42).padding(.bottom, 16)
            navigationGroup(String(localized: "Setup"), tabs: SettingsTab.allCases.filter { !$0.isSystem })
            navigationGroup(String(localized: "System"), tabs: SettingsTab.allCases.filter(\.isSystem))
                .padding(.top, 8)
            Spacer(minLength: 16)
            SettingsDivider()
            HStack(spacing: 7) {
                Circle().fill(store.isEnabled ? SettingsPalette.success : SettingsPalette.ink4)
                    .frame(width: 7, height: 7)
                Text("Enabled").font(.system(size: 12.5, weight: .medium))
                Spacer(minLength: 8)
                Toggle(
                    String(localized: "Enabled"),
                    isOn: Binding(
                        get: { store.isEnabled },
                        set: { enabled in
                            coordinator.setEnabled(enabled) { error in
                                presentedError = SettingsAlert(
                                    title: String(localized: "Couldn’t Change Activation"),
                                    message: error.localizedDescription
                                )
                            }
                        }
                    )
                )
                .labelsHidden().controlSize(.small).tint(SettingsPalette.masterSwitch)
                .disabled(coordinator.isChangingActivation)
            }
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 4)
            .help(
                String(
                    localized:
                        "Turning this off stops the taskbar, Start menu, shortcuts, and app usage recording. You can still change settings."
                )
            )
        }
        .padding(.horizontal, 14).padding(.bottom, 14)
        .frame(width: 224)
        .background(SettingsPalette.sidebar)
    }

    private func navigationGroup(_ title: String, tabs: [SettingsTab]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundColor(SettingsPalette.ink4)
                .padding(.horizontal, 10).padding(.top, 10).padding(.bottom, 3)
            ForEach(tabs, id: \.self) { tab in navigationItem(tab) }
        }
    }

    private func navigationItem(_ tab: SettingsTab) -> some View {
        let selected = tabState.selected == tab
        let hovered = hoveredTab == tab
        return Button {
            tabState.selected = tab
        } label: {
            HStack(spacing: 10) {
                Image(systemName: tab.symbol).font(.system(size: 13)).frame(width: 16, height: 16)
                    .opacity(selected ? 1 : 0.78)
                Text(tab.title).font(.system(size: 12.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .foregroundColor(selected ? .white : hovered ? SettingsPalette.ink : SettingsPalette.ink2)
            .padding(.horizontal, 10).padding(.vertical, 8)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? SettingsPalette.activeTab : hovered ? SettingsPalette.subtle : Color.clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredTab = tab
            } else if hoveredTab == tab {
                hoveredTab = nil
            }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(tabState.selected.title).font(.system(size: 16, weight: .semibold))
            Button {
                showsTabHelp.toggle()
            } label: {
                Image(systemName: "info").font(.system(size: 9, weight: .semibold))
                    .foregroundColor(SettingsPalette.ink3)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(SettingsPalette.card))
                    .overlay(Circle().strokeBorder(SettingsPalette.border))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Help"))
            .popover(isPresented: $showsTabHelp, arrowEdge: .bottom) {
                Text(tabState.selected.help).font(.system(size: 11.5)).foregroundColor(SettingsPalette.ink2)
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading)
                    .padding(.horizontal, 12).padding(.vertical, 10)
            }
            Spacer(minLength: 12)
            Text(store.configurationTitle).font(.system(size: 11, weight: .medium))
                .foregroundColor(SettingsPalette.ink3).lineLimit(1)
                .padding(.horizontal, 10).padding(.vertical, 4)
                .background(Capsule().fill(SettingsPalette.subtle))
                .overlay(Capsule().strokeBorder(SettingsPalette.hairline))
        }
        .padding(.horizontal, 28).frame(height: 56)
    }

    @ViewBuilder private var content: some View {
        switch tabState.selected {
        case .general: GeneralSettingsPane(store: store, coordinator: coordinator, session: tabState)
        case .taskbar: TaskbarSettingsPane(store: store, coordinator: coordinator)
        case .startMenu: StartMenuSettingsPane(store: store, coordinator: coordinator)
        case .display: DisplaySettingsPane(store: store)
        case .dock: DockSettingsPane(store: store, coordinator: coordinator)
        case .information:
            InformationSettingsPane(
                store: store,
                coordinator: coordinator,
                telemetry: telemetry,
                diagnostics: diagnostics,
                collectDiagnostics: collectDiagnostics,
                onShowDebugConsole: onShowDebugConsole,
                onExportDebugSnapshot: onExportDebugSnapshot
            )
        }
    }
}

/// 설정창 전용 색상. 창의 현재 외형에 맞춰 밝은·어두운 값을 선택.
enum SettingsPalette {
    static let sidebar = Color(nsColor: NSColor.settings(light: 0xFFFFFF, dark: 0x252525))
    static let content = Color(nsColor: NSColor.settings(light: 0xFAF8F9, dark: 0x1E1E1F))
    static let card = Color(nsColor: NSColor.settings(light: 0xFFFFFF, dark: 0x29292B))
    static let subtle = Color(nsColor: NSColor.settings(light: 0xF5F3F5, dark: 0x303033))
    static let control = Color(nsColor: NSColor.settingsControl)
    static let ink = Color(nsColor: NSColor.settingsInk)
    static let ink2 = Color(nsColor: NSColor.settings(light: 0x555555, dark: 0xCCCCCC))
    static let ink3 = Color(nsColor: NSColor.settings(light: 0x777777, dark: 0x999999))
    static let ink4 = Color(nsColor: NSColor.settings(light: 0x999999, dark: 0x707075))
    static let hairline = Color(nsColor: NSColor.settings(light: 0xEEEEEE, dark: 0x343437))
    static let border = Color(nsColor: NSColor.settingsBorder)
    static let borderStrong = Color(nsColor: NSColor.settings(light: 0xCCCCCC, dark: 0x55555A))
    static let activeTab = Color(nsColor: NSColor.settings(light: 0x2B2B2B, dark: 0x3A3A3E))
    static let masterSwitch = Color(nsColor: NSColor.settings(light: 0x222222, dark: 0x22A06B))
    static let primaryButton = Color(nsColor: NSColor.settings(light: 0x111111, dark: 0xF0F0F0))
    static let primaryButtonInk = Color(nsColor: NSColor.settings(light: 0xFFFFFF, dark: 0x111111))
    static let accent = Color(nsColor: NSColor.settingsAccent)
    static let danger = Color(red: 229 / 255, green: 72 / 255, blue: 77 / 255)
    static let success = Color(red: 34 / 255, green: 160 / 255, blue: 107 / 255)
    static let warn = Color(red: 217 / 255, green: 119 / 255, blue: 6 / 255)
}

extension NSColor {
    static let settingsControl = settings(light: 0xF2F2F2, dark: 0x353538)
    static let settingsInk = settings(light: 0x222222, dark: 0xF0F0F0)
    static let settingsBorder = settings(light: 0xDDDDDD, dark: 0x414145)
    static let settingsAccent = NSColor(srgbRed: 59 / 255, green: 130 / 255, blue: 246 / 255, alpha: 1)

    /// 그리는 시점의 외형이 어두우면 dark 값을 사용하는 동적 색상.
    static func settings(light: UInt32, dark: UInt32) -> NSColor {
        NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(
                srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                green: CGFloat((hex >> 8) & 0xFF) / 255,
                blue: CGFloat(hex & 0xFF) / 255,
                alpha: 1
            )
        }
    }
}

/// 카드 위 회색 제목과 구분선으로 나눈 행 목록. 제목이 없으면 카드만 표시.
struct SettingsSection<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title {
                Text(title).font(.system(size: 11, weight: .semibold)).foregroundColor(SettingsPalette.ink3)
                    .padding(.horizontal, 2)
            }
            VStack(alignment: .leading, spacing: 0, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(SettingsPalette.card)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(SettingsPalette.hairline)
                )
        }
    }
}

struct SettingsDivider: View {
    var body: some View { Rectangle().fill(SettingsPalette.hairline).frame(height: 1) }
}

/// 카드 안의 보조 띠. 선택 상태·권한 안내와 관련 버튼을 회색 배경에 표시.
struct SettingsBanner<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        HStack(spacing: 8, content: content)
            .font(.system(size: 11.5)).foregroundColor(SettingsPalette.ink2)
            .padding(.horizontal, 16).padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(SettingsPalette.subtle)
    }
}

/// 제목·설명과 오른쪽 컨트롤을 한 행에 배치. 도움말은 설명으로 항상 표시.
struct SettingsRow<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    var detailColor = SettingsPalette.ink3
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                if let detail {
                    Text(detail).font(.system(size: 11)).foregroundColor(detailColor)
                }
            }
            .lineSpacing(1).fixedSize(horizontal: false, vertical: true)
            .opacity(isEnabled ? 1 : 0.42)
            Spacer(minLength: 0)
            HStack(spacing: 8, content: trailing).fixedSize()
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
    }
}

struct SettingsToggle: View {
    let title: String
    var detail: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, detail: detail) { SettingsSwitch(title: title, isOn: $isOn) }
    }
}

/// 행 제목을 손쉬운 사용 이름으로 유지하고 표시 문구는 숨긴 작은 스위치.
struct SettingsSwitch: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(title, isOn: $isOn).labelsHidden().controlSize(.small).tint(SettingsPalette.accent)
    }
}

/// 슬라이더와 현재 값을 나란히 표시. 눈금 없이 정수 단계로 반올림하고 값이 바뀔 때만 전달.
struct SettingsSlider: View {
    let title: String
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let valueText: String
    var onEditingChanged: (Bool) -> Void = { _ in }
    var valueInput: SettingsValueText.Input? = nil

    var body: some View {
        HStack(spacing: 10) {
            Slider(
                value: Binding(
                    get: { value },
                    set: { raw in
                        let rounded = raw.rounded()
                        if rounded != value { value = rounded }
                    }
                ),
                in: bounds,
                onEditingChanged: onEditingChanged
            )
            .controlSize(.small).frame(width: 136)
            .accessibilityLabel(Text(title)).accessibilityValue(Text(valueText))
            SettingsValueText(
                title: title,
                text: valueText,
                input: valueInput
                    ?? .init(
                        value: value,
                        bounds: bounds,
                        set: { entered in
                            onEditingChanged(true)
                            value = entered
                            onEditingChanged(false)
                        }
                    )
            )
        }
    }
}

struct SettingsValueText: View {
    struct Input {
        let value: Double
        let bounds: ClosedRange<Double>
        var step: Double = 1
        let set: (Double) -> Void
    }

    let title: String
    let text: String
    let input: Input
    @Environment(\.isEnabled) private var isEnabled
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        Group {
            if isEditing {
                TextField(title, text: $draft, prompt: Text(text))
                    .labelsHidden().textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.trailing)
                    .frame(width: 58)
                    .focused($isFocused)
                    .task {
                        await Task.yield()
                        if isEditing { isFocused = true }
                    }
                    .onSubmit { finishEditing(commit: true) }
                    .onExitCommand { finishEditing(commit: false) }
                    .onChange(of: isFocused) { focused in
                        if !focused { finishEditing(commit: true) }
                    }
            } else {
                Text(text).lineLimit(1)
                    .frame(minWidth: 58, alignment: .trailing)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2, perform: beginEditing)
                    .accessibilityLabel(Text(title)).accessibilityValue(Text(text))
                    .accessibilityAction { beginEditing() }
            }
        }
        .font(.system(size: 11.5, weight: .medium)).monospacedDigit()
        .foregroundColor(SettingsPalette.ink2)
        .frame(height: 22, alignment: .trailing)
        .onChange(of: isEnabled) { enabled in
            if !enabled { finishEditing(commit: false) }
        }
        .onDisappear { finishEditing(commit: true) }
    }

    private func beginEditing() {
        guard isEnabled else { return }
        draft =
            input.bounds.contains(input.value)
            ? input.value.formatted(.number.grouping(.never).precision(.fractionLength(0...1))) : ""
        isEditing = true
    }

    private func finishEditing(commit: Bool) {
        guard isEditing else { return }
        isEditing = false
        isFocused = false
        guard commit, isEnabled else { return }
        let number = draft.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: Locale.current.decimalSeparator ?? ".", with: ".")
            .map { $0.wholeNumberValue.map(String.init) ?? String($0) }.joined()
        guard let value = Double(number), value.isFinite else { return }
        let clamped = min(max(value, input.bounds.lowerBound), input.bounds.upperBound)
        let snapped =
            input.bounds.lowerBound
            + ((clamped - input.bounds.lowerBound) / input.step).rounded() * input.step
        input.set(min(max(snapped, input.bounds.lowerBound), input.bounds.upperBound))
    }
}

/// 상태를 색으로 구분하는 작은 알약 표시.
struct SettingsPill: View {
    let text: String
    let isPositive: Bool

    var body: some View {
        let tone = isPositive ? SettingsPalette.success : SettingsPalette.warn
        Text(text).font(.system(size: 11, weight: .medium)).foregroundColor(tone)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Capsule().fill(tone.opacity(0.1)))
    }
}

/// 알약 모양 버튼. 주요 동작은 검정, 삭제·초기화는 빨강으로 구분.
struct SettingsButtonStyle: ButtonStyle {
    enum Kind {
        case normal, primary, danger
    }

    var kind = Kind.normal
    var small = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: small ? 11 : 11.5, weight: .medium)).lineLimit(1)
            .foregroundColor(foreground)
            .padding(.horizontal, small ? 10 : 12).frame(height: small ? 25 : 28)
            .background(Capsule().fill(background(pressed: configuration.isPressed)))
            .overlay(Capsule().strokeBorder(border))
            .contentShape(Capsule())
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(isEnabled ? 1 : 0.42)
    }

    private var foreground: Color {
        switch kind {
        case .normal: return SettingsPalette.ink
        case .primary: return SettingsPalette.primaryButtonInk
        case .danger: return SettingsPalette.danger
        }
    }

    private var border: Color {
        switch kind {
        case .normal: return SettingsPalette.border
        case .primary: return SettingsPalette.primaryButton
        case .danger: return SettingsPalette.danger.opacity(0.35)
        }
    }

    private func background(pressed: Bool) -> Color {
        switch kind {
        case .normal: return pressed ? SettingsPalette.control : SettingsPalette.card
        case .primary: return SettingsPalette.primaryButton.opacity(pressed ? 0.88 : 1)
        case .danger: return SettingsPalette.danger.opacity(pressed ? 0.16 : 0.1)
        }
    }
}

struct SettingsAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String

    init(title: String, message: String) {
        self.title = title
        self.message = message
    }

    /// 단축키의 거절 사유와 등록 실패를 사용자가 조치할 수 있는 알림으로 변환.
    init(hotKeyError: HotKeyChangeError, attemptedGlyphs: String) {
        switch hotKeyError {
        case .rejected(.missingPrimaryModifier):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(localized: "Include Command (⌘) or Control (⌃) in the shortcut.")
            )
        case .rejected(.unreliableModifiers):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(
                    localized: "Option or Shift-Option alone can’t be used as modifiers. Try adding Command (⌘)."
                )
            )
        case .rejected(.reservedBySystem):
            self.init(
                title: String(localized: "Can’t Use This Shortcut"),
                message: String(
                    localized:
                        "This shortcut is reserved for the Dock or VoiceOver. Choose a different combination."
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
                message: attemptedGlyphs.isEmpty
                    ? String(localized: "Couldn’t remove the shortcut. Try again.")
                    : String(
                        format: String(localized: "Couldn’t register %@. Try a different shortcut."),
                        attemptedGlyphs
                    )
            )
        }
    }
}
