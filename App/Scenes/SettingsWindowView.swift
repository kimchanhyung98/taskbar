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

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            Divider()
            VStack(alignment: .leading, spacing: 0) {
                Text(tabState.selected.title).font(.system(size: 25, weight: .bold))
                    .padding(.horizontal, 28).padding(.vertical, 24)
                Divider()
                ScrollView {
                    content.disabled(coordinator.isChangingActivation).padding(28).frame(
                        maxWidth: .infinity,
                        alignment: .leading
                    )
                }
                .id(tabState.selected)  // 다른 영역의 스크롤 위치를 이어받지 않도록 초기화.
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .font(.system(size: 14))
        .tint(.primary)
        .toggleStyle(.switch)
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
        .onChange(of: tabState.selected) { _ in coordinator.endLayoutEditing() }
        .alert(item: $presentedError) { alert in
            Alert(title: Text(alert.title), message: Text(alert.message), dismissButton: .default(Text("OK")))
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 12) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable().frame(width: 38, height: 38)
                Text(verbatim: "Taskbar").font(.system(size: 21, weight: .bold)).lineLimit(1)
            }.padding(.horizontal, 12).padding(.top, 28).padding(.bottom, 12)
            VStack(spacing: 4) {
                ForEach(SettingsTab.allCases, id: \.self) { tab in
                    Button {
                        tabState.selected = tab
                    } label: {
                        Text(tab.title).font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, alignment: .leading).padding(13)
                            .background(
                                RoundedRectangle(cornerRadius: 8)
                                    .fill(Color.primary.opacity(tabState.selected == tab ? 0.12 : 0))
                            )
                            .contentShape(Rectangle())
                    }.buttonStyle(.plain)
                        .accessibilityAddTraits(tabState.selected == tab ? .isSelected : [])
                }
            }
            Spacer(minLength: 20)
            Divider()
            SettingsToggle(
                title: String(localized: "Enabled"),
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
            .disabled(coordinator.isChangingActivation)
            .padding(.horizontal, 10).padding(.bottom, 18)
        }
        .padding(.horizontal, 10).frame(width: 184)
        .background(Color.primary.opacity(0.025))
    }

    @ViewBuilder private var content: some View {
        switch tabState.selected {
        case .general: GeneralSettingsPane(store: store, coordinator: coordinator, session: tabState)
        case .taskbar: TaskbarSettingsPane(store: store, coordinator: coordinator)
        case .startMenu: StartMenuSettingsPane(store: store, coordinator: coordinator)
        case .display: DisplaySettingsPane(store: store)
        case .dock: DockSettingsPane(store: store, coordinator: coordinator, session: tabState)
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

/// 설명은 제목 옆 도움말에 모으고 설정값은 컨트롤에서 한 번만 표시.
struct SettingsHelp: View {
    let text: String
    var body: some View {
        Image(systemName: "info.circle").font(.system(size: 10))
            .foregroundStyle(.secondary).frame(width: 16, height: 20)
            .help(text).accessibilityLabel(Text(text))
    }
}

struct SettingsSection<Content: View>: View {
    let title: String
    var help: String? = nil
    @ViewBuilder var content: () -> Content
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !title.isEmpty {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 15, weight: .semibold))
                    if let help { SettingsHelp(text: help) }
                }
            }
            VStack(alignment: .leading, spacing: 16, content: content)
                .padding(16).frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.primary.opacity(0.14)))
        }
    }
}

struct SettingsToggle: View {
    let title: String
    var help: String? = nil
    @Binding var isOn: Bool
    @Environment(\.isEnabled) private var isEnabled
    var body: some View {
        HStack(spacing: 8) {
            Text(title).fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(isEnabled ? Color.primary : Color.secondary)
            if let help { SettingsHelp(text: help) }
            Spacer(minLength: 16)
            Toggle(title, isOn: $isOn).labelsHidden()
        }
    }
}

/// 제목과 선택 컨트롤을 양 끝에 배치하고 긴 번역은 제목에서 줄바꿈.
struct SettingsPicker<Selection: Hashable, Content: View>: View {
    let title: String
    @Binding var selection: Selection
    let content: () -> Content

    init(_ title: String, selection: Binding<Selection>, @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self._selection = selection
        self.content = content
    }

    var body: some View {
        HStack {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 16)
            Picker(title, selection: $selection, content: content).labelsHidden().fixedSize()
        }
    }
}

struct SettingsAlert: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let actionTitle: String?
    let action: (() -> Void)?

    init(title: String, message: String, actionTitle: String? = nil, action: (() -> Void)? = nil) {
        self.title = title
        self.message = message
        self.actionTitle = actionTitle
        self.action = action
    }

    /// 단축키의 거절 사유와 등록 실패를 사용자가 조치할 수 있는 알림으로 변환.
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

/// 창 활성 상태와 공통 강조색에 관계없이 삭제·초기화 버튼의 위험 색상 유지.
struct DestructiveSettingsButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.white)
            .padding(.horizontal, 12).padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(Color(red: 180 / 255, green: 35 / 255, blue: 24 / 255))
            )
            .opacity(!isEnabled ? 0.45 : configuration.isPressed ? 0.75 : 1)
    }
}
