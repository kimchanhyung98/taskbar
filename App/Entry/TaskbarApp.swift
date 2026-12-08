import SwiftUI

@main
@MainActor
enum TaskbarEntry {
    static func main() {
        ProcessEnvironmentScrub.apply()
        if CommandLine.arguments.dropFirst().first == "config" {
            exit(ConfigurationCommand.run(Array(CommandLine.arguments.dropFirst(2))))
        }
        StartupConfiguration.prepareForLaunch()
        AppLanguageOption.migrateUnsupportedSelection()
        TaskbarApp.main()
    }
}

struct TaskbarApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    init() {
        // 越早越好：之后任何被我们启动的应用继承的都是此刻的环境。理由见 `ProcessEnvironmentScrub`。
        ProcessEnvironmentScrub.apply()
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    appDelegate.openSettings(nil)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
    }
}
