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
                        "Includes shortcuts, icons, and pinned apps. Dock settings, login items, and app history are excluded."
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
                "The file replaces settings including language, app usage recording, shortcuts, icons, and pinned apps. Existing app history and system settings are kept."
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
