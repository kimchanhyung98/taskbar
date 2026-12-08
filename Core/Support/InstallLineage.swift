import Foundation

/// 기본값을 쓸 수 있는 저장소 생성 전에 앱의 영구 환경설정 도메인이 비어 있는지 기록.
enum InstallLineage: Equatable {
    case pristine
    case priorUse

    /// 앱 도메인이 없거나 비어 있을 때만 새 설치로 분류.
    static func classify(persistentDomain: [String: Any]?) -> InstallLineage {
        persistentDomain?.isEmpty ?? true ? .pristine : .priorUse
    }

    /// 번들 ID를 확인할 수 없으면 기존 사용자로 처리해 첫 설치용 설정 쓰기 방지.
    static func capture(
        defaults: UserDefaults = .standard,
        bundleID: String? = Bundle.main.bundleIdentifier
    ) -> InstallLineage {
        guard let bundleID, !bundleID.isEmpty else { return .priorUse }
        return classify(persistentDomain: defaults.persistentDomain(forName: bundleID))
    }
}
