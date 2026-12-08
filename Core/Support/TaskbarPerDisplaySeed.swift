import Foundation

enum TaskbarPerDisplaySeed {
    enum Outcome: Equatable {
        case seedPerDisplay
        case consumeWithoutSeeding
        case wait
        case inert
    }

    /// 사용자가 배치를 선택하기 전에 두 화면의 UUID를 확인한 새 설치에만 화면별 표시 적용.
    static func evaluate(
        isSeedPending: Bool,
        hasStoredPlacementChoice: Bool,
        identifiedDisplayCount: Int
    ) -> Outcome {
        guard isSeedPending else { return .inert }
        guard !hasStoredPlacementChoice else { return .consumeWithoutSeeding }
        return identifiedDisplayCount >= 2 ? .seedPerDisplay : .wait
    }
}
