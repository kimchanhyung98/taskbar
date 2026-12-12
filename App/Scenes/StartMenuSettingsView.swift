import AppKit
import SwiftUI

struct StartMenuSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @ObservedObject var coordinator: SettingsCoordinator
    @State private var presentedAlert: SettingsAlert?
    @State private var confirmsHistoryDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection(title: String(localized: "Start Button Icon")) { StartIconPicker(store: store) }
            SettingsSection(title: String(localized: "Layout and Shortcuts")) {
                SettingsRow(title: String(localized: "Open Start menu")) {
                    if store.startMenuShortcut != nil {
                        Button("Remove Shortcut") { applyShortcut(nil) }.buttonStyle(SettingsButtonStyle(small: true))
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
                SettingsDivider()
                IntegerSettingRow(
                    title: String(localized: "Start menu scale"),
                    value: store.startMenuScale,
                    bounds: 70...150,
                    unit: "%",
                    set: store.setStartMenuScale
                )
                SettingsDivider()
                IntegerSettingRow(
                    title: String(localized: "Start menu font size"),
                    value: store.startMenuFontSize,
                    bounds: 10...18,
                    unit: "pt",
                    set: store.setStartMenuFontSize
                )
                SettingsDivider()
                IntegerSettingRow(
                    title: String(localized: "Maximum columns for pinned apps"),
                    value: store.startMenuColumns,
                    bounds: 3...6,
                    set: store.setStartMenuColumns
                )
                SettingsDivider()
                SettingsRow(
                    title: String(localized: "Lock Section Sizes"),
                    detail: String(localized: "Turn off to resize Start menu sections by dragging their dividers.")
                ) {
                    Button("Reset Section Sizes") {
                        var value = store.startMenuPreferences
                        value.listFraction = 0.4
                        value.pinsFraction = 0.65
                        store.setStartMenuPreferences(value)
                    }
                    .buttonStyle(SettingsButtonStyle(small: true))
                    .disabled(
                        store.startMenuPreferences.listFraction == 0.4
                            && store.startMenuPreferences.pinsFraction == 0.65
                    )
                    SettingsSwitch(title: String(localized: "Lock Section Sizes"), isOn: preference(\.locked))
                }
            }
            SettingsSection(title: String(localized: "Content and Usage History")) {
                SettingsToggle(
                    title: String(localized: "Show pinned apps"),
                    isOn: preference(\.showsPins)
                )
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Show all apps"),
                    isOn: preference(\.showsAllApps)
                )
                if store.theme == .windows11 {
                    SettingsDivider()
                    SettingsRow(title: String(localized: "All Apps View")) {
                        Picker(String(localized: "All Apps View"), selection: preference(\.catalogView)) {
                            ForEach(StartMenuCatalogView.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                        .pickerStyle(.segmented).labelsHidden()
                    }
                    .disabled(!store.startMenuPreferences.showsAllApps)
                }
                SettingsDivider()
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
                    if store.theme == .windows11 {
                        SettingsDivider()
                        SettingsRow(title: String(localized: "Recent item type"), detail: recentItemDetail) {
                            Picker(String(localized: "Recent item type"), selection: preference(\.recentSource)) {
                                ForEach(StartMenuRecentSource.allCases, id: \.self) { Text($0.displayName).tag($0) }
                            }
                            .pickerStyle(.menu).labelsHidden()
                        }
                        .disabled(!store.showRecentApps)
                    }
                    SettingsDivider()
                    IntegerSettingRow(
                        title: String(localized: "Recent item limit"),
                        value: store.recentAppLimit,
                        bounds: 1...10,
                        set: store.setRecentAppLimit
                    )
                    .disabled(!store.showRecentApps)
                }
                SettingsDivider()
                SettingsRow(
                    title: String(localized: "Record app usage"),
                    detail: String(
                        localized:
                            "Record app usage while Taskbar is enabled. Turning this off keeps existing history."
                    )
                ) {
                    Button(role: .destructive) {
                        confirmsHistoryDeletion = true
                    } label: {
                        Text("Clear App History")
                    }
                    .buttonStyle(SettingsButtonStyle(kind: .danger, small: true))
                    SettingsSwitch(
                        title: String(localized: "Record app usage"),
                        isOn: Binding(get: { store.recordsAppUsage }, set: store.setRecordsAppUsage)
                    )
                }
            }
        }
        .alert("Clear App History?", isPresented: $confirmsHistoryDeletion) {
            Button("Cancel", role: .cancel) {}
            Button("Clear App History", role: .destructive) { coordinator.clearAppHistory() }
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

    private var recentItemDetail: String? {
        guard store.showRecentApps else { return nil }
        switch store.startMenuPreferences.recentSource {
        case .files:
            return String(
                localized:
                    "If there are no recent files, show downloads. If there are no downloads either, show recent apps."
            )
        case .downloads:
            return String(localized: "If no downloads are found, show recent apps.")
        case .appsAndFiles:
            return String(
                localized: "If no recent files are found, look in Downloads. Recent apps fill any remaining space."
            )
        case .apps: return nil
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
