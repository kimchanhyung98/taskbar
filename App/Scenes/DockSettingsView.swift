import AppKit
import SwiftUI

struct DockSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @State private var applying = false
    @State private var presentedAlert: SettingsAlert?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !store.isEnabled {
                SettingsBanner {
                    Text("Enable Taskbar to change Dock settings here.")
                }
            }
            SettingsSection(title: String(localized: "Dock Visibility")) {
                SettingsToggle(
                    title: String(localized: "Hide macOS Dock"),
                    detail: String(
                        localized:
                            "Turning this off, disabling Taskbar, or quitting restores the previous Dock settings. Changes made outside Taskbar are kept."
                    ),
                    isOn: Binding(
                        get: { store.hidesNativeDock },
                        set: { setDockHidden($0) }
                    )
                )
                SettingsDivider()
                SettingsRow(
                    title: String(localized: "Dock position"),
                    detail: store.hidesNativeDock
                        ? String(localized: "Turn off Dock hiding to change its position.")
                        : String(localized: "The Dock keeps this position after you quit Taskbar.")
                ) {
                    if let position = coordinator.dockPosition {
                        Picker(
                            String(localized: "Dock position"),
                            selection: Binding(
                                get: { position },
                                set: { applyPosition($0) }
                            )
                        ) {
                            ForEach(NativeDockPosition.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                        .disabled(store.hidesNativeDock)
                    } else {
                        Text("Couldn’t read Dock settings.")
                            .font(.system(size: 11)).foregroundColor(SettingsPalette.ink3)
                    }
                }
            }
            .disabled(!store.isEnabled)
            SettingsSection(title: String(localized: "Minimization")) {
                if let preferences = coordinator.dockMinimizePreferences {
                    SettingsRow(
                        title: String(localized: "Minimize effect"),
                        detail: String(
                            localized: "Minimization settings stay in effect when you disable or quit Taskbar."
                        )
                    ) {
                        Picker(
                            String(localized: "Minimize effect"),
                            selection: Binding(
                                get: { preferences.effect },
                                set: { effect in applyMinimize(effect: effect) }
                            )
                        ) {
                            ForEach(DockMinimizeEffect.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    SettingsDivider()
                    SettingsToggle(
                        title: String(localized: "Minimize windows into application icon"),
                        detail: String(
                            localized: "Minimized windows use the app’s Dock icon instead of a separate icon."
                        ),
                        isOn: Binding(get: { preferences.intoApplication }, set: { into in applyMinimize(into: into) })
                    )
                } else {
                    Text("Couldn’t read Dock settings.").font(.system(size: 11)).foregroundColor(SettingsPalette.ink3)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                        .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                }
            }
            .disabled(!store.isEnabled)
            SettingsSection {
                SettingsRow(title: String(localized: "macOS Dock Settings")) {
                    Button("System Settings") {
                        if !coordinator.openNativeDockSettings() {
                            showError(
                                NSError(
                                    domain: "Dock",
                                    code: 1,
                                    userInfo: [
                                        NSLocalizedDescriptionKey: String(
                                            localized:
                                                "Open System Settings and go to Desktop & Dock (on macOS 12, Dock & Menu Bar)."
                                        )
                                    ]
                                )
                            )
                        }
                    }
                }
            }
        }
        .disabled(applying || coordinator.isChangingActivation)
        .task(id: coordinator.isChangingActivation) {
            guard !coordinator.isChangingActivation else { return }
            _ = await coordinator.reconcileNativeDockMirror()
            await coordinator.refreshDockMinimizePreferences()
            await coordinator.refreshDockPosition()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                _ = await coordinator.reconcileNativeDockMirror()
                await coordinator.refreshDockMinimizePreferences()
                await coordinator.refreshDockPosition()
            }
        }
        .alert(item: $presentedAlert) {
            Alert(title: Text($0.title), message: Text($0.message), dismissButton: .default(Text("OK")))
        }
    }

    private func setDockHidden(_ hidden: Bool) {
        applying = true
        Task { @MainActor in
            let outcome = await coordinator.setNativeDockHidden(hidden)
            await coordinator.refreshDockPosition()
            applying = false
            if let error = outcome.error { showError(error) }
        }
    }
    private func applyPosition(_ position: NativeDockPosition) {
        applying = true
        Task { @MainActor in
            let error = await coordinator.applyDockPosition(position)
            applying = false
            if let error { showError(error) }
        }
    }
    private func applyMinimize(effect: DockMinimizeEffect? = nil, into: Bool? = nil) {
        applying = true
        Task { @MainActor in
            let error = await coordinator.applyDockMinimize(effect: effect, intoApplication: into)
            applying = false
            if let error { showError(error) }
        }
    }
    private func showError(_ error: Error) {
        presentedAlert = SettingsAlert(
            title: String(localized: "Couldn’t Change Dock Settings"),
            message: error.localizedDescription
        )
    }
}
