import AppKit
import SwiftUI

/// 버튼 안에서 끌거나 밖으로 나갔다 돌아온 입력은 창 버튼과 같은 탭 판정으로 제외.
private struct LauncherButtonStyle: PrimitiveButtonStyle {
    let onDrag: (() -> NSItemProvider)?

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.chipActivation(onTap: { configuration.trigger() }, onDrag: onDrag)
    }
}

/// 실행 상태와 무관하게 같은 자리에 표시하는 고정 앱.
struct LauncherChip: View {
    @ObservedObject private var iconRevision = AppIconRevision.shared
    let bundleID: String
    let isRunning: Bool
    let isHidden: Bool
    let isLaunching: Bool
    let scale: CGFloat
    let windowEntriesProvider: () -> [WindowMenuEntry]
    let onActivateWindow: (String) -> Void
    var membershipItems: [LauncherMembershipItem]
    var badgeText: String?
    var onDrag: (() -> NSItemProvider)?
    let onOpen: (_ toggleFrontWindow: Bool) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    var body: some View {
        let size = ChipPillMetrics.bareIconSlot * scale
        let side = ChipPillMetrics.chipHeight * scale
        let name = AppDisplayNameResolver.displayName(for: bundleID)
        Button {
            if !isLaunching { onOpen(true) }
        } label: {
            Image(
                nsImage: AppIconResolver.icon(
                    for: bundleID,
                    points: size,
                    displayScale: displayScale,
                    colorScheme: colorScheme,
                    allowsRendering: true
                )
            )
            .resizable().aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
            .chipBadge(badgeText, scale: scale)
            .frame(width: side, height: side)
            .overlay(alignment: .bottom) {
                if isRunning {
                    Circle().fill(Color.primary).frame(width: 2 * scale, height: 2 * scale)
                        .padding(.bottom, scale)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(LauncherButtonStyle(onDrag: onDrag))
        .nativeContextMenu { buildLauncherMenu() }
        .accessibilityLabel(Text(verbatim: name))
        .modifier(ChipLaunchFeedback(isLaunching: isLaunching, badgeText: badgeText))
        .help(badgeText.map { "\(name) · \($0)" } ?? name)
    }

    private var runningApps: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).filter {
            $0.activationPolicy == .regular && ProcessLiveness.isAlive(pid: $0.processIdentifier)
        }
    }

    /// 메뉴를 여는 시점의 창·프로세스·고정 상태로 사용 가능한 동작 구성.
    func buildLauncherMenu() -> NSMenu {
        let menu = NSMenu()
        let windows = isRunning ? windowEntriesProvider() : []
        let apps = runningApps
        if isRunning, FinderTaskbarPolicy.isFinder(bundleID) { AppMenuBuilder.appendFinderItems(to: menu) }
        AppMenuBuilder.appendBrowserItems(to: menu, bundleID: bundleID)
        if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
        let kinds = LauncherMenuPlan.itemKinds(
            isRunning: isRunning,
            isHidden: isHidden,
            hasWindows: !windows.isEmpty,
            hasMembership: !membershipItems.isEmpty
        )
        for kind in kinds {
            switch kind {
            case .windowList:
                AppMenuBuilder.appendWindowList(to: menu, entries: windows, activate: onActivateWindow)
            case .open:
                menu.addItem(ClosureMenuItem(String(localized: "Open")) { onOpen(false) })
            case .show:
                guard !apps.isEmpty else { continue }
                menu.addItem(ClosureMenuItem(String(localized: "Show")) { onOpen(false) })
            case .hide:
                guard !apps.isEmpty else { continue }
                menu.addItem(
                    ClosureMenuItem(String(localized: "Hide")) {
                        for app in apps { _ = app.hide() }
                    }
                )
            case .membership:
                if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
                for item in membershipItems { menu.addItem(AppMenuBuilder.membershipItem(item)) }
            case .quit:
                guard !FinderTaskbarPolicy.isFinder(bundleID), !apps.isEmpty else { continue }
                if menu.items.last?.isSeparatorItem == false { menu.addItem(.separator()) }
                AppMenuBuilder.appendQuitItems(
                    to: menu,
                    bundleID: bundleID,
                    onForceQuit: { for app in apps { _ = app.forceTerminate() } },
                    onQuit: { for app in apps { _ = app.terminate() } }
                )
            }
        }
        return menu
    }
}
