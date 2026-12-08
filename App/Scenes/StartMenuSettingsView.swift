import AppKit
import SwiftUI

struct StartMenuSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @State private var presentedAlert: SettingsAlert?
    @State private var confirmsHistoryDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            SettingsSection(title: String(localized: "Start Button Icon")) { StartIconPicker(store: store) }
            SettingsSection(title: String(localized: "Layout and Shortcuts")) {
                HStack {
                    Text("Open Start menu")
                    Spacer()
                    if store.startMenuShortcut != nil {
                        Button("Remove Shortcut") { applyShortcut(nil) }
                    }
                    HotKeyRecorder(
                        currentGlyphs: store.startMenuShortcut?.glyphs ?? String(localized: "Not set"),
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
                SettingsToggle(
                    title: String(localized: "Lock Section Sizes"),
                    help: String(localized: "Turn off to resize Start menu sections by dragging their dividers."),
                    isOn: preference(\.locked)
                )
                Button("Reset Section Sizes") {
                    var value = store.startMenuPreferences
                    value.listFraction = 0.4
                    value.pinsFraction = 0.65
                    store.setStartMenuPreferences(value)
                }.disabled(
                    store.startMenuPreferences.listFraction == 0.4 && store.startMenuPreferences.pinsFraction == 0.65
                )
            }
            SettingsSection(title: String(localized: "Content")) {
                SettingsToggle(
                    title: String(localized: "Show pinned apps"),
                    isOn: preference(\.showsPins)
                )
                SettingsToggle(
                    title: String(localized: "Show all apps"),
                    isOn: preference(\.showsAllApps)
                )
                if store.theme == .windows11 {
                    SettingsPicker(String(localized: "Recent Items"), selection: preference(\.recentSource)) {
                        ForEach(StartMenuRecentSource.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.disabled(!store.showRecentApps)
                    SettingsPicker(String(localized: "All Apps View"), selection: preference(\.catalogView)) {
                        ForEach(StartMenuCatalogView.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }.disabled(!store.startMenuPreferences.showsAllApps)
                }
                if store.theme == .windows10 {
                    SettingsToggle(
                        title: String(localized: "Show frequently used apps"),
                        isOn: Binding(get: { store.showFrequentApps }, set: store.setShowFrequentApps)
                    )
                } else {
                    SettingsToggle(
                        title: store.theme == .windows11
                            ? String(localized: "Show recent items") : String(localized: "Show recent apps"),
                        isOn: Binding(get: { store.showRecentApps }, set: store.setShowRecentApps)
                    )
                    IntegerSettingRow(
                        title: String(localized: "Recent item limit"),
                        value: store.recentAppLimit,
                        bounds: 1...10,
                        set: store.setRecentAppLimit
                    )
                    .disabled(!store.showRecentApps)
                }
            }
            SettingsSection(title: String(localized: "Usage History")) {
                SettingsToggle(
                    title: String(localized: "Record app usage"),
                    help: String(
                        localized:
                            "Record recent and frequent apps while Taskbar is running. Turning this off keeps existing history."
                    ),
                    isOn: Binding(get: { store.recordsAppUsage }, set: store.setRecordsAppUsage)
                )
                HStack {
                    Text("Recent and frequent apps")
                    Spacer()
                    Button(role: .destructive) {
                        confirmsHistoryDeletion = true
                    } label: {
                        Text("Clear History")
                    }
                    .buttonStyle(DestructiveSettingsButtonStyle())
                }
            }
        }
        .alert("Clear App History?", isPresented: $confirmsHistoryDeletion) {
            Button("Cancel", role: .cancel) {}
            Button("Clear History", role: .destructive) { coordinator.clearAppHistory() }
        } message: {
            Text(
                "Recent and frequent app history will be deleted. Pinned apps and files are kept. Recording continues if enabled."
            )
        }
        .alert(item: $presentedAlert) { alert in
            Alert(
                title: Text(alert.title),
                message: Text(alert.message),
                dismissButton: .default(Text("OK"))
            )
        }
    }

    private func preference<Value>(_ path: WritableKeyPath<StartMenuPreferences, Value>) -> Binding<Value> {
        Binding(
            get: { store.startMenuPreferences[keyPath: path] },
            set: { value in
                var preferences = store.startMenuPreferences
                preferences[keyPath: path] = value
                store.setStartMenuPreferences(preferences)
            }
        )
    }

    private func applyShortcut(_ stored: StoredHotKeyShortcut?) {
        if case .failure(let error) = coordinator.applyStartMenuShortcut(stored) {
            presentedAlert = SettingsAlert(hotKeyError: error, attemptedGlyphs: stored?.glyphs ?? "")
        }
    }
}
