import Foundation

/// A native membership-menu descriptor shared by launcher and window chips.
struct LauncherMembershipItem {
    let label: String
    /// nil = ordinary command; non-nil = native NSMenuItem check state.
    var isChecked: Bool? = nil
    let action: () -> Void
}

extension LauncherMembershipItem {
    @MainActor
    static func items(
        bundleID: String,
        isKept: Bool,
        controller: AppMembershipController
    ) -> [LauncherMembershipItem] {
        [
            LauncherMembershipItem(label: String(localized: "Keep in Dock"), isChecked: isKept) {
                controller.setKept(bundleID, enabled: !isKept)
            }
        ]
    }
}
