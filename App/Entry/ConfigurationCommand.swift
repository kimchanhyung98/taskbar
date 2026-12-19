import AppKit

/// UI 초기화 전 처리하는 구성 명령.
/// 구성을 표준 출력으로 내보낼 때 JSON만 출력해 파이프·chezmoi에서 사용 가능.
@MainActor
enum ConfigurationCommand {
    static let usage = """
        Usage: Taskbar config export [FILE|-]
               Taskbar config validate FILE
               Taskbar config import FILE
        Startup also reads ~/.config/taskbar/settings.json when its contents change.
        Import requires Taskbar to be closed. Settings and pinned apps are replaced.
        OS Dock settings, login items, activation, permissions and usage history are not transferred.
        """

    static func run(_ arguments: [String]) -> Int32 {
        guard let action = arguments.first, ["export", "validate", "import"].contains(action),
            arguments.count <= 2, action == "export" || arguments.count == 2
        else {
            print(usage)
            return arguments.isEmpty || arguments == ["--help"] ? 0 : 2
        }
        do {
            let path = arguments.count == 2 ? arguments[1] : "-"
            if action == "export" {
                let id = Bundle.main.bundleIdentifier ?? TaskbarIdentity.releaseID
                let suite = "Taskbar.Configuration.Export." + UUID().uuidString
                let values = UserDefaults.standard.persistentDomain(forName: id) ?? [:]
                guard let snapshot = ConfigurationSnapshotDefaults(suiteName: suite, values: values) else {
                    throw ConfigurationError.invalid
                }
                let config = TaskbarConfiguration(
                    exporting: snapshot,
                    persistentDomainName: suite,
                    migrationSourceDomainName: id
                )
                var data = try config.encoded()
                data.append(0x0A)
                if path == "-" {
                    FileHandle.standardOutput.write(data)
                } else {
                    try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                }
            } else {
                let config = try TaskbarConfiguration.read(from: URL(fileURLWithPath: path))
                if action == "import" {
                    let ownPID = ProcessInfo.processInfo.processIdentifier
                    let running = NSRunningApplication.runningApplications(
                        withBundleIdentifier: Bundle.main.bundleIdentifier ?? TaskbarIdentity.releaseID
                    )
                    guard !running.contains(where: { $0.processIdentifier != ownPID && !$0.isTerminated }) else {
                        throw ConfigurationError.appRunning
                    }
                    try config.applyWhileStopped()
                    UserDefaults.standard.synchronize()
                }
                print(action == "validate" ? "Configuration is valid." : "Configuration imported.")
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
            return 1
        }
    }
}
