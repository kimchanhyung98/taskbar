import AppKit
import SwiftUI

struct DockSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @ObservedObject var session: SettingsTabState
    @State private var applying = false
    @State private var presentedAlert: SettingsAlert?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection(title: String(localized: "Dock Visibility")) {
                SettingsRow(
                    title: String(localized: "Dock wake delay"),
                    detail: String(
                        localized:
                            "Dock visibility settings are restored when Taskbar is paused or quits. Changes made outside Taskbar are preserved."
                    )
                ) {
                    SettingsSlider(
                        title: String(localized: "Dock wake delay"),
                        value: Binding(
                            get: {
                                Double(
                                    AppSettingsStore.sliderIndexFromDelay(
                                        session.dockDelayDraft ?? store.nativeDockAutoHideDelay
                                    )
                                )
                            },
                            set: { index in
                                let delay = AppSettingsStore.delayFromSliderIndex(Int(index.rounded()))
                                session.dockDelayDraft = delay == store.nativeDockAutoHideDelay ? nil : delay
                            }
                        ),
                        bounds: 0...Double(AppSettingsStore.sliderIndexMax),
                        valueText: AutoHideToggleMenuModel.delayDisplayName(
                            sliderIndex: AppSettingsStore.sliderIndexFromDelay(
                                session.dockDelayDraft ?? store.nativeDockAutoHideDelay
                            )
                        )
                    )
                    Button("Apply") { applyDelay() }
                        .buttonStyle(SettingsButtonStyle(kind: .primary, small: true))
                        .disabled(session.dockDelayDraft == nil)
                }
            }
            .disabled(!store.isEnabled)
            SettingsSection(title: String(localized: "Minimization")) {
                if let preferences = coordinator.dockMinimizePreferences {
                    SettingsRow(
                        title: String(localized: "Minimize effect"),
                        detail: String(
                            localized: "These system preferences remain in effect when Taskbar is paused or quits."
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
        .onChange(of: store.nativeDockAutoHideDelay) { delay in
            if session.dockDelayDraft == delay { session.dockDelayDraft = nil }
        }
        .task(id: coordinator.isChangingActivation) {
            guard !coordinator.isChangingActivation else { return }
            _ = await coordinator.reconcileNativeDockMirror()
            await coordinator.refreshDockMinimizePreferences()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                _ = await coordinator.reconcileNativeDockMirror()
                await coordinator.refreshDockMinimizePreferences()
            }
        }
        .alert(item: $presentedAlert) {
            Alert(title: Text($0.title), message: Text($0.message), dismissButton: .default(Text("OK")))
        }
    }

    /// 적용에 성공한 초안만 해제. 실패하면 사용자가 같은 값으로 재시도 가능.
    private func applyDelay() {
        guard let delay = session.dockDelayDraft else { return }
        applying = true
        Task { @MainActor in
            let outcome = await coordinator.applyNativeDock(target: delay)
            applying = false
            if let error = outcome.error {
                showError(error)
            } else if session.dockDelayDraft == delay {
                session.dockDelayDraft = nil
            }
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
