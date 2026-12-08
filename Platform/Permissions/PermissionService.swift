import ApplicationServices
import Foundation

/// 손쉬운 사용 신뢰 상태·시스템 안내 요청·볼륨 읽기 전용 여부를 제공하는 주입 가능한 I/O 경계.
/// WindowLab에서도 사용하므로 설치 위치 분류는 호출자가 담당.
struct PermissionService {
    private static let trustQueue = DispatchQueue(label: "taskbar.accessibility-trust", qos: .userInitiated)
    private let trustCheck: () -> Bool
    private let promptRequest: () -> Bool
    private let readOnlyVolumeCheck: (URL) -> Bool?

    init(
        trustCheck: @escaping () -> Bool = { AXIsProcessTrusted() },
        promptRequest: @escaping () -> Bool = {
            AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
        },
        readOnlyVolumeCheck: @escaping (URL) -> Bool? = PermissionService.systemReadOnlyVolumeCheck
    ) {
        self.trustCheck = trustCheck
        self.promptRequest = promptRequest
        self.readOnlyVolumeCheck = readOnlyVolumeCheck
    }

    func hasRequiredPermissions() -> Bool {
        trustCheck()
    }

    /// 시스템 권한 응답이 늦어져도 앱의 이벤트 처리가 계속되도록 별도 큐에서 조회.
    func queryTrust() async -> Bool {
        await withCheckedContinuation { continuation in
            Self.trustQueue.async { continuation.resume(returning: trustCheck()) }
        }
    }

    /// 안정된 설치 위치에서만 미승인 사본에 대한 시스템 안내 요청. 안내는 비동기이며 반환값은 요청 시점의 신뢰 상태.
    @discardableResult
    func requestAccessibilityPermission() -> Bool {
        promptRequest()
    }

    /// 볼륨이 분리되는 등 메타데이터를 읽지 못하면 nil 반환.
    func isReadOnlyVolume(_ url: URL) -> Bool? {
        readOnlyVolumeCheck(url)
    }

    static func systemReadOnlyVolumeCheck(_ url: URL) -> Bool? {
        (try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly
    }
}
