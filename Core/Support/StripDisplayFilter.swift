import Foundation

/// 모든 화면의 공유 순서가 확정된 뒤 표시 대상만 화면별로 필터링.
/// 순서 저장소에 필터 결과를 보내면 다른 화면의 항목이 없는 것으로 처리됨.
struct StripDisplayFilter: Equatable {
    enum Subject: Equatable {
        case launcher
        case runningWithoutWindow(displayUUID: String?)
        case window(displayUUID: String?)
    }

    let scope: String?
    let connectedUUIDs: Set<String>
    let primaryUUID: String?

    static let unfiltered = StripDisplayFilter(scope: nil, connectedUUIDs: [], primaryUUID: nil)

    static func forTaskbar(
        on display: String?,
        buttonScope: TaskbarDisplayButtonScope,
        connectedUUIDs: Set<String>,
        primaryUUID: String?
    ) -> StripDisplayFilter {
        guard let display, buttonScope != .allDisplays else { return .unfiltered }
        if buttonScope == .mainAndOwningDisplay, display == (primaryUUID ?? connectedUUIDs.min()) {
            return .unfiltered
        }
        return Self(scope: display, connectedUUIDs: connectedUUIDs, primaryUUID: primaryUUID)
    }

    /// 실행기는 모든 화면에 표시. 창과 실행 중인 앱은 소속 화면이 없으면 주 화면 또는 UUID 정렬상 첫 화면에 표시.
    func shows(_ subject: Subject) -> Bool {
        guard let scope else { return true }
        switch subject {
        case .launcher:
            return true
        case .runningWithoutWindow(let key), .window(let key):
            guard let key, connectedUUIDs.contains(key) else {
                return scope == (primaryUUID ?? connectedUUIDs.min())
            }
            return key == scope
        }
    }
}
