import Foundation
import ServiceManagement

enum LaunchAtLoginState: Equatable {
    /// macOS 12의 로그인 항목 목록을 열 수 없는 상태. OS 버전 미지원과는 별개.
    case unsupported
    case off
    case on
    case requiresApproval
}

struct LaunchAtLoginMenuPresentation: Equatable {
    var title: String
    var isEnabled: Bool
    var isChecked: Bool
    var showsSettingsItem: Bool

    init(title: String, isEnabled: Bool, isChecked: Bool, showsSettingsItem: Bool) {
        self.title = title
        self.isEnabled = isEnabled
        self.isChecked = isChecked
        self.showsSettingsItem = showsSettingsItem
    }

    /// 승인 대기는 체크 표시 없이 시스템 설정 진입점 제공.
    init(state: LaunchAtLoginState) {
        switch state {
        case .unsupported:
            title = String(localized: "Open at Login (Unavailable)")
            isEnabled = false
            isChecked = false
            showsSettingsItem = false
        case .off:
            title = String(localized: "Open at Login")
            isEnabled = true
            isChecked = false
            showsSettingsItem = false
        case .on:
            title = String(localized: "Open at Login")
            isEnabled = true
            isChecked = true
            showsSettingsItem = false
        case .requiresApproval:
            title = String(localized: "Open at Login (Pending Approval)")
            isEnabled = true
            isChecked = false
            showsSettingsItem = true
        }
    }
}

enum LaunchAtLoginMenuModel {
    /// 사용할 수 없는 상태는 무시하고, 승인 대기는 다시 활성화 요청.
    static func requestedEnabledValue(afterSelecting state: LaunchAtLoginState) -> Bool? {
        switch state {
        case .unsupported:
            return nil
        case .off, .requiresApproval:
            return true
        case .on:
            return false
        }
    }
}

@MainActor
protocol LaunchAtLoginServicing {
    func currentState() async -> LaunchAtLoginState
    func setEnabled(_ enabled: Bool) throws
    func openSystemSettings()
}

/// macOS 13 이상은 SMAppService, macOS 12는 기존 로그인 항목 목록 사용.
/// 읽기는 백그라운드 큐에서, 변경과 설정 열기는 메인 스레드에서 호출.
protocol LaunchAtLoginBackend: Sendable {
    func readState() -> LaunchAtLoginState
    func setEnabled(_ enabled: Bool) throws
    func openSettings()
}

@MainActor
final class LaunchAtLoginService: LaunchAtLoginServicing {
    private let backend: any LaunchAtLoginBackend
    private let readerQueue = DispatchQueue(
        label: "\(TaskbarIdentity.bundleID).launch-at-login-reader",
        qos: .userInitiated
    )

    init(backend: any LaunchAtLoginBackend = LaunchAtLoginService.systemBackend()) {
        self.backend = backend
    }

    /// 메뉴 표시를 막지 않도록 전용 직렬 큐에서 시스템 상태 조회.
    func currentState() async -> LaunchAtLoginState {
        let backend = backend
        let readerQueue = readerQueue
        return await withCheckedContinuation { continuation in
            readerQueue.async {
                continuation.resume(returning: backend.readState())
            }
        }
    }

    func setEnabled(_ enabled: Bool) throws {
        try backend.setEnabled(enabled)
    }

    func openSystemSettings() {
        backend.openSettings()
    }

    /// 현재 실행 중인 번들을 등록. 개발 빌드에서는 DerivedData의 앱 경로가 로그인 항목이 됨.
    nonisolated static func systemBackend() -> any LaunchAtLoginBackend {
        if #available(macOS 13.0, *) {
            return ModernLoginItemBackend()
        }
        return LegacyLoginItemBackend(list: SharedFileListLoginItems(), bundleURL: Bundle.main.bundleURL)
    }
}

/// macOS 13 이상 로그인 항목 관리. 등록 후 승인 대기는 실패와 구분.
@available(macOS 13.0, *)
struct ModernLoginItemBackend: LaunchAtLoginBackend {
    func readState() -> LaunchAtLoginState {
        Self.mapStatus(SMAppService.mainApp.status)
    }

    func setEnabled(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    func openSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// 승인 대기와 활성 상태를 구분하고 미등록·미발견 상태는 꺼짐으로 표시.
    private static func mapStatus(_ status: SMAppService.Status) -> LaunchAtLoginState {
        switch status {
        case .enabled:
            return .on
        case .requiresApproval:
            return .requiresApproval
        case .notRegistered, .notFound:
            return .off
        @unknown default:
            return .off
        }
    }
}

enum LaunchAtLoginError: LocalizedError {
    /// 기존 로그인 항목 목록을 열 수 없는 상태.
    case unsupported
    /// 시스템이 항목 추가 또는 삭제를 거부한 상태.
    case writeFailed

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return String(localized: "Open at Login isn’t available on this Mac.")
        case .writeFailed:
            return String(localized: "Couldn’t update the Login Items list.")
        }
    }
}
