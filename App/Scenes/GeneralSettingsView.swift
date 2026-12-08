import AppKit
import SwiftUI

struct GeneralSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var session: SettingsTabState
    // 외부 설정 갱신이 카드 선택을 해제해도 열린 확인창의 대상은 유지.
    @State private var confirmingTheme: TaskbarTheme?
    @State private var presentedAlert: SettingsAlert?

    var body: some View {
        presets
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
                if let action = alert.action, let title = alert.actionTitle {
                    return Alert(
                        title: Text(alert.title),
                        message: Text(alert.message),
                        primaryButton: .default(Text(title), action: action),
                        secondaryButton: .cancel(Text("Later"))
                    )
                }
                return Alert(
                    title: Text(alert.title),
                    message: Text(alert.message),
                    dismissButton: .default(Text("OK"))
                )
            }
    }

    private var presets: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Base Configuration").font(.system(size: 15, weight: .semibold))
            HStack(spacing: 10) {
                ForEach(TaskbarTheme.allCases, id: \.self) { theme in
                    let selected =
                        session.pendingTheme == theme
                        || (session.pendingTheme == nil && !store.isThemeCustomized && store.theme == theme)
                    Button {
                        session.pendingTheme = theme
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            PresetIllustration(theme: theme).frame(height: 55).clipShape(
                                RoundedRectangle(cornerRadius: 6)
                            )
                            Text(theme.displayName).font(.system(size: 14, weight: .semibold))
                            Text(theme.settingsSummary).font(.system(size: 11)).foregroundStyle(.secondary)
                        }.padding(10).frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.035)))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10).stroke(
                                    Color.primary.opacity(selected ? 0.9 : 0.15),
                                    lineWidth: selected ? 2 : 1
                                )
                            )
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            HStack {
                Text(
                    String(
                        format: String(localized: "Current configuration: %@"),
                        store.isThemeCustomized ? String(localized: "Custom settings") : store.theme.displayName
                    )
                )
                .font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Apply Configuration…") { confirmingTheme = session.pendingTheme }
                    .disabled(
                        session.pendingTheme == nil || (session.pendingTheme == store.theme && !store.isThemeCustomized)
                    )
            }
        }
    }

}

private struct PresetIllustration: View {
    let theme: TaskbarTheme
    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: theme == .recommended ? [.gray, .black] : [.blue.opacity(0.5), .cyan.opacity(0.25)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            HStack(spacing: 3) {
                if theme == .windows11 { Spacer() }
                ForEach(0..<4) { _ in
                    RoundedRectangle(cornerRadius: 1).fill(Color.primary.opacity(0.6)).frame(width: 5, height: 5)
                }
                Spacer()
            }.padding(5).background(Color.white.opacity(0.5))
        }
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
        VStack(alignment: .leading, spacing: 16) {
            Text(theme.resetConfirmationTitle).font(.title2.bold())
            Text(
                "Taskbar and Start menu settings and shortcuts will be reset. Language, usage recording, pinned apps, history, and system settings are kept."
            )
            .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                VStack(spacing: 9) {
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
                        String(localized: "Show/hide taskbar"),
                        store.edgeToggleShortcut?.glyphs ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs,
                        GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs
                    )
                    row(
                        String(localized: "Open Start menu"),
                        store.startMenuShortcut?.glyphs ?? String(localized: "Not set"),
                        String(localized: "Not set")
                    )
                }.padding(14)
            }.frame(maxHeight: 300).background(Color.primary.opacity(0.04)).cornerRadius(8)
            HStack {
                Spacer()
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction)
                Button("Apply", action: apply).keyboardShortcut(.defaultAction)
            }
        }.padding(24).frame(width: 500)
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
    private func row(_ title: String, _ before: String, _ after: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            if before != after { Text(before + " →").foregroundStyle(.secondary) }
            Text(after).fontWeight(before == after ? .regular : .semibold)
        }.font(.callout)
    }
}
