import AppKit
import SwiftUI

/// 콘텐츠 높이로 창을 구성하고 화면 높이가 부족한 경우에만 스크롤 허용.
struct PermissionOnboardingWindowContent: View {
    @ObservedObject var coordinator: PermissionRecoveryCoordinator

    var body: some View {
        ScrollView(.vertical) {
            PermissionOnboardingView(coordinator: coordinator)
        }
        .frame(width: PermissionOnboardingView.contentWidth)
    }
}

struct PermissionOnboardingView: View {
    /// 권한 안내의 단일 상태 공급자.
    @ObservedObject var coordinator: PermissionRecoveryCoordinator

    /// 문구 길이에 따라 너비가 흔들리지 않도록 고정하고 fittingSize로 높이만 측정.
    static let contentWidth: CGFloat = 520

    private var presentation: PermissionPresentation {
        coordinator.presentation ?? .waiting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            Text(message)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
            if presentation == .stalled || presentation == .recoveryStalled {
                troubleshootingBox
            }
            HStack(spacing: 8) {
                Spacer()
                actions
            }
        }
        .padding(28)
        .frame(width: Self.contentWidth, alignment: .leading)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: symbolName)
                .font(.system(size: 28))
                .foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.title3.weight(.semibold))
                Text(subtitle)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var troubleshootingBox: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Switch already on but nothing happens?")
                .font(.callout.weight(.semibold))
            Text(
                "In System Settings, use the plus button to select the Taskbar app at the path below, then turn it on."
            )
            .font(.callout)
            .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: Bundle.main.bundleURL.path)
                .textSelection(.enabled)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.secondary.opacity(0.1))
        )
    }

    // MARK: - 권한 안내 문구

    private var symbolName: String {
        switch presentation {
        case .moveToApplications: return "folder.badge.plus"
        case .waiting, .stalled: return "lock.shield"
        case .recoveryWaiting, .recoveryStalled: return "exclamationmark.shield"
        case .restoringWindows, .relaunching: return "arrow.clockwise"
        case .relaunchFailed: return "xmark.octagon"
        }
    }

    private var title: String {
        switch presentation {
        case .moveToApplications: return String(localized: "Move Taskbar to Applications")
        case .waiting, .stalled: return String(localized: "Turn On Accessibility Permission")
        case .recoveryWaiting, .recoveryStalled: return String(localized: "Accessibility Permission Was Revoked")
        case .restoringWindows: return String(localized: "Restoring Windows…")
        case .relaunching: return String(localized: "Restarting Taskbar…")
        case .relaunchFailed: return String(localized: "Restart Failed")
        }
    }

    private var subtitle: String {
        switch presentation {
        case .moveToApplications:
            return String(localized: "This copy is running from a temporary or read-only location.")
        case .waiting, .stalled:
            return String(localized: "Taskbar needs this permission to read and manage your windows.")
        case .recoveryWaiting, .recoveryStalled:
            return String(localized: "Taskbar will restart itself once you grant it again.")
        case .restoringWindows: return String(localized: "Putting the windows it moved back where they were.")
        case .relaunching: return String(localized: "This will only take a moment.")
        case .relaunchFailed: return String(localized: "Taskbar is still running. You can try again.")
        }
    }

    private var message: String {
        switch presentation {
        case .moveToApplications:
            return String(
                localized: """
                    macOS ties Accessibility permission to one specific copy of an app. This copy is running from a \
                    temporary or read-only location, so turning the switch on will not take effect — and the permission \
                    record stays behind in System Settings after the disk image is ejected. \
                    Drag Taskbar to your Applications folder and open it from there.
                    """
            )
        case .waiting, .stalled:
            return String(
                format: String(
                    localized:
                        "Turn on Taskbar in %@. This window closes by itself once you do, and the taskbar finishes starting."
                ),
                settingsPath
            )
        case .recoveryWaiting, .recoveryStalled:
            return String(
                format: String(
                    localized:
                        "Taskbar just lost its Accessibility permission, so the taskbar has been put away. Turn Taskbar back on in %@."
                ),
                settingsPath
            )
        case .restoringWindows, .relaunching:
            return String(localized: "Nothing to do here — just a moment.")
        case let .relaunchFailed(message):
            return String(
                format: String(
                    localized:
                        "Couldn’t start a new instance of Taskbar: %@\n\nYou can click Retry, or quit and open it manually from your Applications folder."
                ),
                message
            )
        }
    }

    private var settingsPath: String {
        if #available(macOS 27, *) {
            return String(localized: "System Settings > Privacy & Security > Device Control and Data Access")
        }
        if #available(macOS 13, *) {
            return String(localized: "System Settings > Privacy & Security > Accessibility")
        }
        return String(localized: "System Preferences > Security & Privacy > Privacy > Accessibility")
    }

    // MARK: - 권한 안내 버튼 동작

    /// 권한 대기·복구·재시작 단계에 맞는 동작만 제공.
    @ViewBuilder
    private var actions: some View {
        switch presentation {
        case .moveToApplications:
            quitButton
            Button("Open Applications Folder") { coordinator.openApplications() }
                .keyboardShortcut(.defaultAction)

        case .waiting, .recoveryWaiting:
            quitButton
            Button("Open System Settings") { coordinator.openSettings() }
                .keyboardShortcut(.defaultAction)

        case .stalled, .recoveryStalled:
            quitButton
            Button("Check Again") { coordinator.recheck() }
            Button("Open System Settings") { coordinator.openSettings() }
                .keyboardShortcut(.defaultAction)

        case .restoringWindows, .relaunching:
            ProgressView()
                .controlSize(.small)

        case .relaunchFailed:
            quitButton
            Button("Retry") { coordinator.retryRelaunch() }
                .keyboardShortcut(.defaultAction)
        }
    }

    private var quitButton: some View {
        Button("Quit") { coordinator.quit() }
            .keyboardShortcut(.cancelAction)
    }
}
