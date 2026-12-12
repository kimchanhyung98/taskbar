import AppKit
import SwiftUI

struct DisplaySettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @State private var screens = DisplayIdentity.connectedScreenOptions()
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection(title: String(localized: "Displays")) {
                displayPicker
                SettingsDivider()
                SettingsRow(
                    title: String(localized: "Windows to show"),
                    detail: String(localized: "Choose whether to include windows from other virtual desktops.")
                ) {
                    Picker(
                        String(localized: "Windows to show"),
                        selection: Binding(get: { store.taskbarDesktopScope }, set: store.setTaskbarDesktopScope)
                    ) {
                        ForEach(TaskbarDesktopScope.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
            }
            SettingsSection(title: String(localized: "Window Placement")) {
                if store.edgeAutoHideEnabled {
                    SettingsBanner {
                        Text("Set the taskbar to Always Visible for either overlap setting to take effect.")
                    }
                }
                SettingsToggle(
                    title: String(localized: "Keep maximized and tiled windows clear of the taskbar"),
                    detail: String(
                        localized: "Reduce the height of maximized windows and tiles along the bottom of the screen."
                    ),
                    isOn: Binding(get: { store.windowLiftEnabled }, set: store.setWindowLiftEnabled)
                )
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Keep regular windows above the taskbar"),
                    detail: String(
                        localized:
                            "After you finish moving or resizing a regular window, reduce its height if it overlaps the taskbar."
                    ),
                    isOn: Binding(get: { store.generalWindowLiftEnabled }, set: store.setGeneralWindowLiftEnabled)
                )
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Reduce taskbar flicker during full-screen transitions"),
                    detail: String(
                        localized:
                            "Detects when you switch full-screen modes without recording what you type."
                    ),
                    isOn: Binding(get: { store.fullscreenIntentEnabled }, set: store.setFullscreenIntentEnabled)
                )
            }
        }.onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) {
            _ in
            screens = DisplayIdentity.connectedScreenOptions()
        }
    }
    @ViewBuilder
    private var displayPicker: some View {
        let options = TaskbarScreenMenuPresentation(
            placement: store.taskbarScreenPlacement,
            buttonScope: nil,
            connectedScreens: screens
        ).items

        SettingsRow(title: String(localized: "Taskbar displays")) {
            Picker(
                String(localized: "Taskbar displays"),
                selection: Binding(
                    get: { options.first(where: \.isChecked)?.selection.token ?? "" },
                    set: { token in
                        if token == TaskbarScreenMode.allScreens.rawValue {
                            store.setTaskbarScreenPlacement(.allScreens)
                        } else {
                            store.selectTaskbarScreen(token: token, screens: screens)
                        }
                    }
                )
            ) {
                ForEach(options, id: \.selection.token) { item in
                    Text(item.title).tag(item.selection.token)
                }
            }
            .pickerStyle(.menu).labelsHidden().frame(maxWidth: 220)
        }
        if store.taskbarScreenPlacement.showsOnEveryDisplay {
            SettingsDivider()
            SettingsRow(title: String(localized: "Show taskbar buttons on")) {
                Picker(
                    String(localized: "Show taskbar buttons on"),
                    selection: Binding(get: { store.displayButtonScope }, set: store.setDisplayButtonScope)
                ) {
                    ForEach(TaskbarDisplayButtonScope.allCases, id: \.self) { scope in
                        Text(scope.displayName).tag(scope)
                    }
                }
                .pickerStyle(.menu).labelsHidden().frame(maxWidth: 220)
            }
        }
    }
}
