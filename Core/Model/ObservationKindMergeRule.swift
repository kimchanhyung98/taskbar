import Foundation

enum ObservationKindMergeRule {
    /// 두 관측 중 우선순위가 높은 이벤트를 선택하고 동률이면 기존 값 유지.
    static func preferred(
        _ lhs: SystemObservation.ObservationKind?,
        _ rhs: SystemObservation.ObservationKind
    ) -> SystemObservation.ObservationKind {
        guard let lhs else { return rhs }
        return priority(rhs) < priority(lhs) ? rhs : lhs
    }

    /// 숨김과 최소화처럼 상태를 바꾸는 이벤트를 단순 제목·목록 갱신보다 먼저 반영.
    private static func priority(_ kind: SystemObservation.ObservationKind) -> Int {
        switch kind {
        case .hidden:
            return 0
        case .minimized:
            return 1
        case .unhidden:
            return 2
        case .restored:
            return 3
        case .appeared:
            return 4
        case .disappeared:
            return 5
        case .titleChanged:
            return 6
        case .unchanged:
            return 7
        }
    }
}
