import Foundation

/// 네이티브 메뉴를 열 때 고정 여부를 읽어 체크 표시를 구성.
struct LauncherMembershipItem {
    let label: String
    var isChecked: Bool? = nil
    let action: () -> Void

    /// 고정 가능한 앱에 현재 체크 상태와 전환 동작 제공.
    @MainActor
    static func items(
        bundleID: String,
        store: KeptAppStore,
        pinnedSlotSettings: AppSettingsStore?
    ) -> [LauncherMembershipItem] {
        guard store.canKeep(bundleID) else { return [] }
        var items = [
            LauncherMembershipItem(label: String(localized: "Pin to Taskbar"), isChecked: store.contains(bundleID)) {
                store.toggle(bundleID)
            }
        ]
        if let settings = pinnedSlotSettings {
            items.append(
                LauncherMembershipItem(
                    label: String(localized: "Lock pinned app order"),
                    isChecked: settings.pinnedAppOrderLocked
                ) {
                    settings.setPinnedAppOrderLocked(!settings.pinnedAppOrderLocked)
                }
            )
        }
        return items
    }
}
