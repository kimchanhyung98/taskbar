import Foundation

/// 다중 화면 작업표시줄을 화면 배열 인덱스가 아닌 디스플레이 UUID로 식별.
enum TaskbarDisplaySet {
    struct Diff: Equatable {
        /// 현재 화면 순서로 추가할 UUID.
        let added: [String]
        /// 이전 화면 순서로 제거할 UUID.
        let removed: [String]
        /// 현재 화면 순서로 유지할 UUID.
        let kept: [String]
    }

    /// 화면 연결 전후의 UUID 목록에서 패널 추가·제거·유지 대상을 계산.
    static func diff(previous: [String], current: [String]) -> Diff {
        let previousSet = Set(previous)
        let currentSet = Set(current)
        return Diff(
            added: current.filter { !previousSet.contains($0) },
            removed: previous.filter { !currentSet.contains($0) },
            kept: current.filter { previousSet.contains($0) }
        )
    }

    /// 화면이 없으면 패널을 해제하고, 화면은 있으나 UUID가 없으면 단일 패널 사용.
    static func desiredUnitKeys(
        placement: TaskbarScreenPlacement,
        connectedKeys: [String],
        physicalDisplayCount: Int
    ) -> [String?] {
        guard physicalDisplayCount > 0 else { return [] }
        guard placement.showsOnEveryDisplay, !connectedKeys.isEmpty else { return [nil] }
        return connectedKeys
    }

    /// 화면별 Space에서는 일치하는 패널에만 전달하고, 공유 Space에서는 포인터 위치 패널 우선.
    static func spaceSwitchTarget<Unit>(
        for displayUUID: String,
        units: [Unit],
        separateSpaces: Bool,
        unitDisplayUUID: (Unit) -> String?,
        pointerUnit: @autoclosure () -> Unit?
    ) -> Unit? {
        if let match = units.first(where: { unitDisplayUUID($0) == displayUUID }) { return match }
        guard !separateSpaces else { return nil }
        return pointerUnit() ?? units.first
    }
}
