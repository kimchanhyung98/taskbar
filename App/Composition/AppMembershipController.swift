import Foundation

/// 앱 보존과 서랍 배치 변경의 공통 진입점.
@MainActor
final class AppMembershipController: ObservableObject {
    private let keptAppStore: KeptAppStore
    private let drawerStore: DrawerStore

    init(
        keptAppStore: KeptAppStore,
        drawerStore: DrawerStore
    ) {
        self.keptAppStore = keptAppStore
        self.drawerStore = drawerStore
    }

    /// 메뉴의 앱 보존 변경. 서랍 배치는 유지.
    func setKept(_ bundleID: String, enabled: Bool) {
        guard keptAppStore.canKeep(bundleID) else { return }
        if enabled {
            keptAppStore.add(bundleID)
        } else {
            keptAppStore.remove(bundleID)
        }
    }

    /// Placement-only move: this API never touches kept.
    ///
    /// Auto-enabling kept on stash is a **drag-landing** policy, not a placement-API one —
    /// `DragController.endDrag()` calls `applyDragLanding` below for it, and an app dropped from
    /// Finder onto the capsule (`PanelCoordinator.stashDroppedApplications`) sets kept itself.
    /// Menus offer no drawer placement action; drag is the only way in.
    func moveToDrawer(_ bundleID: String) {
        guard !bundleID.isEmpty else { return }
        drawerStore.add(bundleID)
    }

    /// Placement-only move out of the drawer, for an app dropped from outside onto the bar: a kept
    /// app still placed in the drawer shows only there, so the drop would otherwise land nothing on
    /// the bar. Same transaction as dragging its drawer cell out (`DragController.convertDrawerToStrip`).
    func moveOutOfDrawer(_ bundleID: String) {
        guard drawerStore.contains(bundleID) else { return }
        drawerStore.remove(bundleID)
    }

    /// 서랍으로 끌어 넣은 앱은 종료 후에도 보존. 미리보기와 취소는 기존 보존 상태를 유지.
    func applyDragLanding(bundleID: String, originSource: DragSource) {
        guard
            DragConversionPlan.enablesKeptOnDrop(
                originSource: originSource,
                endedInDrawer: drawerStore.contains(bundleID)
            )
        else { return }
        keptAppStore.add(bundleID)
    }

}

/// Defensive, side-effect-free projections used by the strip, drawer, and capsule.
enum AppMembershipProjection {
    /// Full placement list. Hidden members remain here so their drawer order is
    /// stable when a later launch makes them visible again.
    static func drawerMembers(drawerIDs: [String]) -> [String] {
        filteredUnique(drawerIDs, excluding: [])
    }

    /// Core drawer visibility rule: placement is durable, but a chip is rendered
    /// only while the app runs or kept keeps it reachable. Messaging identity is no
    /// longer an independent retention condition — kept alone decides.
    static func visibleDrawerIDs(
        drawerIDs: [String],
        keptIDs: [String],
        runningIDs: Set<String>
    ) -> [String] {
        let retained = Set(keptIDs).union(runningIDs)
        return filteredUnique(drawerIDs, excluding: []).filter { retained.contains($0) }
    }

    /// 角标读取范围（2026-08-23 起与消息区解绑）：**身份** ∩ 在跑 − 抽屉。
    /// 抽屉里的图标不画角标，条上也没有它的卡，读了也没处画，所以剔掉省一趟 AX。
    /// 输出按字典序，让 `BadgeStore` 的「变了才重走」比较稳定。
    static func badgeEligibleIDs(
        isMessagingApp: (String) -> Bool,
        drawerIDs: [String],
        runningIDs: Set<String>
    ) -> [String] {
        let drawer = Set(drawerIDs)
        return
            runningIDs
            .filter { !$0.isEmpty && !drawer.contains($0) && isMessagingApp($0) }
            .sorted()
    }

    static func drawerPreview(
        drawerIDs: [String],
        keptIDs: [String],
        runningIDs: Set<String>,
        limit: Int
    ) -> [String] {
        Array(
            visibleDrawerIDs(
                drawerIDs: drawerIDs,
                keptIDs: keptIDs,
                runningIDs: runningIDs
            ).prefix(max(0, limit))
        )
    }

    private static func filteredUnique(_ bundleIDs: [String], excluding excluded: Set<String>) -> [String] {
        var seen = Set<String>()
        return bundleIDs.filter { bundleID in
            !bundleID.isEmpty && !excluded.contains(bundleID) && seen.insert(bundleID).inserted
        }
    }
}
