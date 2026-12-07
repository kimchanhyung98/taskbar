import SwiftUI

extension DockStripView {
    /// 화면별 모드에서만 표시 필터를 적용하고 전체 작업 순서와 표시 데이터를 함께 구성.
    func makeProjection(combines: Bool = false) -> StripProjection {
        let items = StripItem.items(from: runtime.snapshot)
        let table = displayTopologyStore.table
        let filter = StripDisplayFilter.forTaskbar(
            on: displayUUID,
            buttonScope: settingsStore.displayButtonScope,
            connectedUUIDs: table.connectedUUIDs,
            primaryUUID: table.primaryUUID
        )
        return StripProjection(
            snapshotItems: items,
            pinnedBundleIDs: keptAppStore.bundleIDs,
            displayFilter: filter,
            hiddenDesktopWindowIDs: runtime.hiddenDesktopWindowIDs,
            noWindowHome: runtime.noWindowHomeByBundle,
            heldTitles: runtime.heldLabelTitlesByChipID,
            frontWindowChipIDs: FrontWindowIndicatorDecision.frontWindowChipIDs(
                items: items,
                optimisticStates: runtime.optimisticStatesByWindowID
            ),
            order: {
                stripOrderStore.reconciled(
                    current: $0,
                    appKeyOf: $1,
                    groupTasksByApp: combines || settingsStore.groupTasksByApp
                )
            },
            displayName: AppDisplayNameResolver.displayName(for:)
        )
    }

    func freshProjection() -> StripProjection { makeProjection() }
}
