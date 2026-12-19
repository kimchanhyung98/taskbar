import AppKit
import SwiftUI

struct ChipView: View {
    @ObservedObject private var iconRevision = AppIconRevision.shared
    @EnvironmentObject var runtime: AppRuntime
    @EnvironmentObject var settings: AppSettingsStore
    @EnvironmentObject var keptAppStore: KeptAppStore
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale
    @State private var isPressed = false
    @State private var isHovered = false

    let item: StripItem
    let labelTitle: String
    let scale: CGFloat
    let labelSizing: ChipLabelSizing
    let isFrontWindow: Bool
    let tooltipAnchor: CGRect
    let onWindowTitleTooltipEvent: (WindowTitleTooltipEvent) -> Void
    let onDrag: (() -> NSItemProvider)?
    var badgeText: String? = nil
    var groupMembers: [StripItem] = []
    var isPinnedSlot = false
    var isLaunching = false

    private var theme: DockThemeTokens { .resolved(for: colorScheme) }

    private var effectiveStatus: String {
        runtime.optimisticStatesByWindowID[item.actionWindowID]?.status.rawValue ?? item.status
    }

    private var appName: String { item.bundleIdentifier.map(AppDisplayNameResolver.displayName(for:)) ?? item.appID }

    private var fullTitle: String {
        WindowDisplayTitle.resolve(rawTitle: item.isAppLevelFallback ? nil : item.title, fallbackName: appName)
    }

    var body: some View {
        let fullTitle = self.fullTitle
        let title = TaskTitlePresentation(
            title: groupMembers.count > 1 ? appName : (item.isAppLevelFallback ? fullTitle : labelTitle),
            status: effectiveStatus,
            marksWindowState: settings.marksWindowState
        )
        let labelWidth = ChipPillMetrics.labelWidth(scale: scale, sizing: labelSizing)
        let fontSize = CGFloat(settings.titleFontSize)
        let showsTitle = groupMembers.isEmpty && settings.showsTaskTitles
        let tooltipTitle = badgeText.map { "\(fullTitle) · \($0)" } ?? fullTitle
        let candidate = WindowTitleTooltipRequest.candidate(
            item: item,
            title: tooltipTitle,
            previewTitle: fullTitle,
            anchorVisibleRect: tooltipAnchor,
            isHovered: isHovered,
            previewsEnabled: settings.windowPreviewsEnabled && !isLaunching,
            groupMembers: groupMembers,
            appName: appName
        ) {
            badgeText != nil
                || WindowTitleTextMetrics.needsTooltip(
                    visibleTitle: showsTitle ? title.text : nil,
                    fontSize: fontSize,
                    availableWidth: labelWidth
                )
        }
        let request = isHovered ? candidate : nil

        HStack(spacing: ChipPillMetrics.iconSpacing * scale) {
            appIcon
            if showsTitle {
                WindowChipTitleLabel(
                    title: title.text,
                    fontSize: fontSize,
                    width: labelWidth,
                    color: (title.isDimmed ? theme.labelInactive : theme.labelActive).color
                )
            }
        }
        .frame(
            width: isPinnedSlot
                ? ChipPillMetrics.chipHeight * scale
                : ChipPillMetrics.slotWidth(showsTitle: showsTitle, scale: scale, sizing: labelSizing),
            height: ChipPillMetrics.chipHeight * scale
        )
        .background {
            RoundedRectangle(cornerRadius: 3)
                .fill(isFrontWindow ? theme.focusedSlot.color : theme.hoveredSlot.color.opacity(isHovered ? 1 : 0))
        }
        .overlay(alignment: .bottom) {
            if groupMembers.count > 1 || isPinnedSlot {
                Capsule().fill(Color.primary).frame(width: (groupMembers.count > 1 ? 10 : 3) * scale, height: 2 * scale)
                    .padding(.bottom, scale)
            }
        }
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .chipPressGesture(isPressed: $isPressed, onTap: activateButton, onDrag: onDrag)
        .nativeContextMenu { buildChipMenu() }
        .accessibilityLabel(Text(verbatim: groupMembers.count > 1 ? appName : fullTitle))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { activateButton() }
        .modifier(ChipLaunchFeedback(isLaunching: isLaunching, badgeText: badgeText))
        .onChange(of: request) { updated in
            if let updated {
                onWindowTitleTooltipEvent(.update(updated))
            } else {
                onWindowTitleTooltipEvent(.exit(chipID: item.id))
            }
        }
        .onChange(of: candidate) { updated in
            guard !isHovered, let updated, updated.previewTarget != nil else { return }
            onWindowTitleTooltipEvent(.refreshPreview(updated))
        }
        .onChange(of: tooltipAnchor.isEmpty) { isEmpty in
            if isEmpty { onWindowTitleTooltipEvent(.removed(chipID: item.id)) }
        }
        .onDisappear { onWindowTitleTooltipEvent(.removed(chipID: item.id)) }
    }

    private func activateButton() {
        guard !isLaunching else { return }
        guard groupMembers.count > 1 else {
            if settings.minimizesFrontWindowOnClick {
                runtime.toggle(windowID: item.actionWindowID)
            } else {
                runtime.activate(windowID: item.actionWindowID)
            }
            return
        }
        onWindowTitleTooltipEvent(.removed(chipID: item.id))
        let menu = AppMenuBuilder.groupedWindowsMenu(members: groupMembers, runtime: runtime)
        let anchor =
            tooltipAnchor.isEmpty ? NSEvent.mouseLocation : NSPoint(x: tooltipAnchor.minX, y: tooltipAnchor.maxY)
        menu.popUp(positioning: nil, at: anchor, in: nil)
    }

    private var appIcon: some View {
        let size = ChipPillMetrics.iconSlot * scale
        return Image(
            nsImage: AppIconResolver.icon(
                for: item.bundleIdentifier ?? item.appID,
                points: size,
                displayScale: displayScale,
                colorScheme: colorScheme,
                allowsRendering: true
            )
        )
        .resizable()
        .aspectRatio(contentMode: .fit)
        .frame(width: size, height: size)
        .chipBadge(badgeText, scale: scale)
        .chipPressScale(isPressed)
    }

    // MARK: - 창 버튼 바로 가기 메뉴

    private var isFinderChip: Bool { FinderTaskbarPolicy.isFinder(item.bundleIdentifier) }

    /// 앱 대표 칩과 개별 창 칩의 동작을 구분하여 최신 상태로 메뉴 구성.
    private func buildChipMenu() -> NSMenu {
        let bid = item.bundleIdentifier
        if groupMembers.count > 1 {
            let menu = AppMenuBuilder.groupedWindowsMenu(members: groupMembers, runtime: runtime)
            if isFinderChip { AppMenuBuilder.appendFinderItems(to: menu) }
            AppMenuBuilder.appendBrowserItems(to: menu, bundleID: bid, pid: item.pid)
            appendMembershipItems(to: menu)
            if !isFinderChip, Set(groupMembers.map(\.pid)).count == 1 {
                menu.addItem(.separator())
                AppMenuBuilder.appendQuitItems(to: menu, bundleID: bid, pid: item.pid) {
                    runtime.quit(windowID: item.actionWindowID)
                }
            }
            return menu
        }
        let menu = NSMenu()
        if item.isAppLevelFallback, let listBid = bid {
            AppMenuBuilder.appendWindowList(
                to: menu,
                entries: WindowListMenuPlan.entries(
                    snapshot: runtime.snapshot,
                    bundleID: listBid,
                    fallbackTitle: AppDisplayNameResolver.displayName(for: listBid)
                ),
                activate: { runtime.activate(windowID: $0) }
            )
        }
        if item.isAppLevelFallback {
            if isFinderChip { AppMenuBuilder.appendFinderItems(to: menu) }
            AppMenuBuilder.appendBrowserItems(to: menu, bundleID: bid, pid: item.pid)
            if effectiveStatus == "hidden" {
                menu.addItem(
                    ClosureMenuItem(String(localized: "Show")) { runtime.activate(windowID: item.actionWindowID) }
                )
            } else {
                menu.addItem(ClosureMenuItem(String(localized: "Hide")) { runtime.hide(windowID: item.actionWindowID) })
            }
            appendMembershipItems(to: menu)
            if !isFinderChip {
                menu.addItem(.separator())
                AppMenuBuilder.appendQuitItems(to: menu, bundleID: bid, pid: item.pid) {
                    runtime.quit(windowID: item.actionWindowID)
                }
            }
        } else {
            if isFinderChip { AppMenuBuilder.appendFinderItems(to: menu) }
            menu.addItem(
                ClosureMenuItem(String(localized: "New Window")) { runtime.newWindow(windowID: item.actionWindowID) }
            )
            AppMenuBuilder.appendBrowserItems(to: menu, bundleID: bid, pid: item.pid)
            if effectiveStatus == "minimized" {
                menu.addItem(
                    ClosureMenuItem(String(localized: "Restore")) { runtime.activate(windowID: item.actionWindowID) }
                )
            } else {
                menu.addItem(
                    ClosureMenuItem(String(localized: "Minimize")) { runtime.minimize(windowID: item.actionWindowID) }
                )
            }
            if effectiveStatus == "hidden" {
                menu.addItem(
                    ClosureMenuItem(String(localized: "Show")) { runtime.activate(windowID: item.actionWindowID) }
                )
            } else {
                menu.addItem(
                    ClosureMenuItem(String(localized: "Hide App")) { runtime.hide(windowID: item.actionWindowID) }
                )
            }
            appendMembershipItems(to: menu)
            menu.addItem(.separator())
            menu.addItem(
                ClosureMenuItem(String(localized: "Close Window")) {
                    for wid in item.memberWindowIDs { runtime.close(windowID: wid) }
                }
            )
            AppMenuBuilder.appendQuitItems(to: menu, bundleID: bid, pid: item.pid) {
                runtime.quit(windowID: item.actionWindowID)
            }
        }
        return menu
    }

    /// 번들 식별자가 있는 앱에만 작업 표시줄 고정 항목 추가.
    private func appendMembershipItems(to menu: NSMenu) {
        guard let bid = item.bundleIdentifier else { return }
        let items = LauncherMembershipItem.items(
            bundleID: bid,
            store: keptAppStore,
            pinnedSlotSettings: isPinnedSlot ? settings : nil
        )
        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        for descriptor in items {
            menu.addItem(AppMenuBuilder.membershipItem(descriptor))
        }
    }
}

extension AppMenuBuilder {
    /// 결합 버튼에서 고른 창을 활성화하거나 닫기 전에 같은 대상인지 재확인.
    @MainActor static func groupedWindowsMenu(members: [StripItem], runtime: AppRuntime) -> NSMenu {
        let menu = NSMenu()
        let close = NSMenu()
        for item in members {
            guard let target = WindowPreviewTarget(item: item) else { continue }
            let name = item.bundleIdentifier.map(AppDisplayNameResolver.displayName(for:)) ?? item.appID
            let title = WindowDisplayTitle.resolve(
                rawTitle: item.isAppLevelFallback ? nil : item.title,
                fallbackName: name
            )
            let entry = ClosureMenuItem(title) {
                if target.isCurrent(in: runtime.snapshot) { runtime.activate(windowID: target.actionWindowID) }
            }
            if item.status == WindowStatus.active.rawValue { entry.state = .on }
            menu.addItem(entry)
            if item.canClose {
                close.addItem(
                    ClosureMenuItem(title) {
                        for windowID in target.closeWindowIDs(in: runtime.snapshot) {
                            runtime.close(windowID: windowID)
                        }
                    }
                )
            }
        }
        if !close.items.isEmpty {
            menu.addItem(.separator())
            let entry = NSMenuItem(title: String(localized: "Close Window"), action: nil, keyEquivalent: "")
            entry.submenu = close
            menu.addItem(entry)
        }
        return menu
    }
}
