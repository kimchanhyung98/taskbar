import AppKit
import SwiftUI

struct DisplaySettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    @State private var screens = DisplayIdentity.connectedScreenOptions()
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            SettingsSection(title: String(localized: "Displays")) {
                displayPicker
                Divider()
                SettingsPicker(
                    String(localized: "Windows to show"),
                    selection: Binding(get: { store.taskbarDesktopScope }, set: store.setTaskbarDesktopScope)
                ) {
                    ForEach(TaskbarDesktopScope.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            SettingsSection(title: String(localized: "Window Placement")) {
                SettingsToggle(
                    title: String(localized: "Keep maximized windows above the taskbar"),
                    isOn: Binding(get: { store.windowLiftEnabled }, set: store.setWindowLiftEnabled)
                )
                Divider()
                SettingsToggle(
                    title: String(localized: "Keep regular windows above the taskbar"),
                    help: String(
                        localized:
                            "After you finish moving or resizing a regular window, reduce its height if it overlaps the taskbar."
                    ),
                    isOn: Binding(get: { store.generalWindowLiftEnabled }, set: store.setGeneralWindowLiftEnabled)
                )
                Divider()
                SettingsToggle(
                    title: String(localized: "Predict full-screen transitions to prevent taskbar flicker"),
                    help: String(
                        localized:
                            "Recognizes full-screen buttons, shortcuts, and Space gestures. Typed text is never recorded."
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

        SettingsPicker(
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
        if store.taskbarScreenPlacement.showsOnEveryDisplay {
            SettingsPicker(
                String(localized: "Show taskbar buttons on"),
                selection: Binding(get: { store.displayButtonScope }, set: store.setDisplayButtonScope)
            ) {
                ForEach(TaskbarDisplayButtonScope.allCases, id: \.self) { scope in
                    Text(scope.displayName).tag(scope)
                }
            }
        }
    }
}
