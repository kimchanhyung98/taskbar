import Foundation

/// 多屏任务条的单元集合纯判定（③④，2026-09-02）。编排层据此决定要建 / 拆哪些
/// `PanelCoordinator` 单元。**按 display UUID 记屏，永不按 `NSScreen.screens` 序号。**
enum TaskbarDisplaySet {
    struct Diff: Equatable {
        /// 顺序与 `current` 一致。
        let added: [String]
        /// 顺序与 `previous` 一致。
        let removed: [String]
        /// 顺序与 `current` 一致。
        let kept: [String]
    }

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
