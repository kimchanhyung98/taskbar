import Foundation

/// 첫 실행에서 Dock 숨김 안내를 표시할지 결정. 설정 조회 실패와 숨김 꺼짐을 구분.
enum WelcomeGuideDecision {
    enum Outcome: Equatable {
        /// 사용자가 Dock 설정을 선택할 수 있도록 안내 표시.
        case present
        /// 추가 안내가 필요 없으므로 확인한 것으로 기록.
        case skipAndMarkSeen
        /// 일시적 조회 실패는 표시를 미루며 다음 실행에서 다시 판단.
        case skipWithoutMarking
    }

    /// 기존 확인 여부, 쓰기 가능 여부, 실제 Dock 자동 숨김 상태의 순서로 판단.
    static func evaluate(
        hasSeenWelcome: Bool,
        canWriteDockPreferences: Bool,
        dockAutohideEnabled: Bool?
    ) -> Outcome {
        // 사용자가 이미 선택한 경우에는 이후 시스템 설정과 관계없이 다시 안내하지 않음.
        if hasSeenWelcome { return .skipAndMarkSeen }

        // Dock 쓰기가 금지된 환경에서는 적용할 수 없는 안내를 영구 생략.
        guard canWriteDockPreferences else { return .skipAndMarkSeen }

        guard let dockAutohideEnabled else {
            // 상태를 읽지 못하면 확인 기록을 남기지 않아 다음 실행에서 재시도.
            return .skipWithoutMarking
        }

        // 이미 자동 숨김이면 확인으로 기록해 사용자가 나중에 숨김을 꺼도 안내가 다시 뜨지 않도록 처리.
        if dockAutohideEnabled { return .skipAndMarkSeen }

        return .present
    }
}
