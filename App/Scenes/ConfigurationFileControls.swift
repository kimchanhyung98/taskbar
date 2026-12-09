import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// 파일 선택·확인만 담당. 검증과 실제 적용은 공통 구성 모델과 조정자에 위임.
struct ConfigurationFileControls: View {
    @ObservedObject var coordinator: SettingsCoordinator
    @State private var pending: TaskbarConfiguration?
    @State private var errorMessage: String?
    @State private var importedLanguageChanged = false

    var body: some View {
        SettingsSection(title: String(localized: "Configuration File")) {
            SettingsRow(
                title: String(localized: "Back Up and Restore Settings (JSON)"),
                detail: String(
                    localized:
                        "Save settings, shortcuts, icons, and pinned apps as JSON. System Dock settings, login items, and usage history are excluded."
                ) + " "
                    + String(
                        localized:
                            "At startup, ~/.config/taskbar/settings.json is applied when its contents change. The file is never modified."
                    )
            ) {
                Button("Save Configuration", action: save)
                Button("Load Configuration", action: load)
            }
        }
        .alert("Load Configuration?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }))
        {
            Button("Cancel", role: .cancel) { pending = nil }
            Button("Apply") { apply() }
        } message: {
            Text(
                "Settings, shortcuts, icons, and pinned apps will be replaced. Usage history and system settings are kept."
            )
        }
        .alert(
            "Configuration Error",
            isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
        .alert("Language", isPresented: $importedLanguageChanged) {
            Button("OK") { importedLanguageChanged = false }
        } message: {
            Text("The language change takes effect after Taskbar restarts.")
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try coordinator.configuration().encoded().write(to: url, options: .atomic) } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { pending = try TaskbarConfiguration.read(from: url) } catch { errorMessage = error.localizedDescription }
    }

    private func apply() {
        guard let value = pending else { return }
        pending = nil
        do {
            let oldLanguage = coordinator.configuration().language
            try coordinator.importConfiguration(value)
            importedLanguageChanged = value.language != oldLanguage
        } catch is HotKeyChangeError {
            errorMessage = String(
                localized:
                    "The configuration’s keyboard shortcuts could not be registered. Your settings have been kept."
            )
        } catch { errorMessage = error.localizedDescription }
    }
}
