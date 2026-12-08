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

    /// 개발 프로세스에서 상속한 환경 변수가 외부 앱 실행에 전달되지 않도록 초기화.
    init() {
        ProcessEnvironmentScrub.apply()
    }

    /// SwiftUI의 설정 명령을 AppDelegate가 관리하는 설정 창에 연결.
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
