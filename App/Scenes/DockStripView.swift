import AppKit
import SwiftUI

struct DockStripView: View {
    @EnvironmentObject var runtime: AppRuntime
    @EnvironmentObject var keptAppStore: KeptAppStore
    @EnvironmentObject var runningApplicationStore: RunningApplicationStore
    @EnvironmentObject var badgeStore: BadgeStore
    @EnvironmentObject var stripOrderStore: StripOrderStore
    @EnvironmentObject var settingsStore: AppSettingsStore
    @EnvironmentObject var displayTopologyStore: DisplayTopologyStore
    @EnvironmentObject var dragController: DragController
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.displayScale) private var displayScale

    let stripSurfaceID: String
    let displayUUID: String?
    let onToggleStartMenu: () -> Void
    let onStartButtonCreated: (MenuHostNSView) -> Void
    let onWindowTitleTooltipEvent: (WindowTitleTooltipEvent) -> Void
    let onRequestTaskbarMenu: (NSEvent, NSView) -> Void

    @State var taskFrames: [String: CGRect] = [:]
    @State var taskViewport: CGRect = .zero
    @State private var pinnedViewport: CGRect = .zero
    @State private var pinnedFrames: [String: CGRect] = [:]
    @State private var insertionX: CGFloat?
    @State private var insertionArea: StripDragArea?

    private var height: CGFloat { settingsStore.dockPanelHeight.points }
    private var scale: CGFloat { settingsStore.dockPanelHeight.scale }
    private func taskSlot(combines: Bool) -> CGFloat {
        ChipPillMetrics.slotWidth(
            showsTitle: !combines && settingsStore.showsTaskTitles,
            scale: scale,
            sizing: settingsStore.chipLabelSizing
        )
    }

    var body: some View {
        let started = HoverTrace.now()
        let projection = makeProjection()
        let displayedBundleIDs =
            settingsStore.showsBadges || settingsStore.badgeAttentionEnabled
            ? Set(projection.pinnedBundleIDs).union(projection.badgeEntryIDByBundle.keys) : []
        let _ = HoverTrace.span("makeProjection", since: started)
        let _ = HoverTrace.stripBody(
            items: projection.tasks.count + projection.pinnedBundleIDs.count,
            surface: stripSurfaceID
        )
        GeometryReader { geometry in
            let expanded = areaWidths(
                projection: projection,
                taskCount: projection.tasks.count,
                width: geometry.size.width,
                combines: false
            )
            let combines = StripButtons.shouldCombine(
                mode: settingsStore.taskbarCombineMode,
                taskCount: projection.tasks.count,
                taskAreaWidth: expanded.tasks,
                taskSlot: taskSlot(combines: false)
            )
            let buttonProjection =
                combines && !settingsStore.groupTasksByApp ? makeProjection(combines: true) : projection
            let buttons = StripButtons(
                projection: buttonProjection,
                mode: settingsStore.taskbarCombineMode,
                taskAreaWidth: expanded.tasks,
                taskSlot: taskSlot(combines: false)
            )
            let _ = StripProjectionRegistry.shared.store(
                buttonProjection,
                buttons: buttons,
                surface: stripSurfaceID,
                displayUUID: displayUUID
            )
            let widths =
                buttons.combines
                ? areaWidths(
                    projection: projection,
                    taskCount: buttons.tasks.count,
                    width: geometry.size.width,
                    combines: true
                ) : expanded
            HStack(spacing: 0) {
                startButton
                if widths.pinned > 0 {
                    pinnedApps(buttonProjection, buttons: buttons, width: widths.pinned)
                }
                tasks(buttonProjection, buttons: buttons, width: widths.tasks)
            }
            .frame(
                width: geometry.size.width,
                alignment: settingsStore.taskbarAlignment == .center ? .center : .leading
            )
            .background(NativeMenuHost(popUpHandler: onRequestTaskbarMenu))
            .overlay {
                if widths.sideMargin > 0, let displayUUID,
                    dragController.canDropTaskFromAnotherSurface(on: stripSurfaceID)
                {
                    let margin = Color.clear.frame(width: widths.sideMargin, height: height)
                        .contentShape(Rectangle())
                        .onDrop(
                            of: [StripDragArea.tasks.contentType],
                            delegate: StripReorderDrop(
                                accepts: { dragController.canDropTaskFromAnotherSurface(on: stripSurfaceID) },
                                update: { _ in },
                                commit: { _ in
                                    dragController.dropOnDisplayMargin(
                                        surface: stripSurfaceID,
                                        displayUUID: displayUUID,
                                        validIDs: projection.liveOrderIDs
                                    )
                                }
                            )
                        )
                    HStack(spacing: 0) {
                        margin
                        Spacer(minLength: 0)
                        margin
                    }
                }
            }
        }
        .frame(height: height)
        .background(
            TaskbarBackdrop(
                transparency: Double(settingsStore.taskbarTransparency),
                usesGlass: settingsStore.usesGlassBackground
            )
        )
        .onAppear {
            syncOrder(projection)
            badgeStore.setDisplayedBundleIDs(displayedBundleIDs, for: stripSurfaceID)
        }
        .onChange(of: displayedBundleIDs) { ids in
            badgeStore.setDisplayedBundleIDs(ids, for: stripSurfaceID)
        }
        .onChange(of: projection.liveOrderIDs) { _ in syncOrder(freshProjection()) }
        .onChange(of: keptAppStore.bundleIDs) { _ in syncOrder(freshProjection()) }
        .onChange(of: settingsStore.pinnedAppOrderLocked) { locked in
            if locked, dragController.draggingPayload?.area == .pinned { dragController.cancelDrag() }
        }
        .onChange(of: dragController.draggingPayload?.id) { _ in
            insertionArea = nil
            insertionX = nil
        }
        .onDisappear {
            StripProjectionRegistry.shared.remove(surface: stripSurfaceID)
            badgeStore.removeSurface(stripSurfaceID)
            if dragController.draggingPayload?.surface == stripSurfaceID { dragController.cancelDrag() }
        }
    }

    private func areaWidths(
        projection: StripProjection,
        taskCount: Int,
        width: CGFloat,
        combines: Bool
    ) -> StripAreaWidths {
        StripAreaWidths(
            alignment: settingsStore.taskbarAlignment,
            overflowMode: settingsStore.taskbarOverflowMode,
            barWidth: width,
            barHeight: height,
            pinnedCount: projection.pinnedBundleIDs.count,
            taskCount: max(taskCount, dragController.draggingPayload?.area == .tasks ? 1 : 0),
            taskSlot: taskSlot(combines: combines)
        )
    }

    private var startButton: some View {
        // 꽉 찬 Windows 로고와 투명 여백이 있는 앱 아이콘의 시각 크기 보정. 클릭 영역은 바 높이 유지.
        let iconSize: CGFloat
        switch settingsStore.startIcon {
        case "win10", "win11": iconSize = 16
        case "apps": iconSize = ChipPillMetrics.iconSlot
        default: iconSize = 22
        }
        return Button(action: onToggleStartMenu) {
            StartButtonIcon(key: settingsStore.startIcon, png: settingsStore.startIconPNG)
                .foregroundStyle(.primary)
                .frame(width: iconSize * scale, height: iconSize * scale)
                .frame(width: height, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Start"))
        .help(Text("Start"))
        .overlay(NativeMenuHost(popUpHandler: onRequestTaskbarMenu, onCreate: onStartButtonCreated))
    }

    private func pinnedDrag(_ bundleID: String) -> (() -> NSItemProvider)? {
        guard !settingsStore.pinnedAppOrderLocked else { return nil }
        return {
            dragController.begin(
                DragPayload(area: .pinned, id: bundleID, bundleID: bundleID, item: nil, surface: stripSurfaceID)
            )
        }
    }

    /// 고정 순서의 앱을 별도 가로 영역에 표시하고 같은 영역의 재정렬만 허용.
    private func pinnedApps(_ projection: StripProjection, buttons: StripButtons, width: CGFloat) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 0) {
                ForEach(projection.pinnedBundleIDs, id: \.self) { bid in
                    let isLaunching = buttons.showsPinnedLaunchFeedback(
                        bid,
                        launchingBundleIDs: runtime.launchingBundleIDs
                    )
                    Group {
                        if let members = buttons.membersByApp[bid], let item = members.first {
                            ChipView(
                                item: item,
                                labelTitle: item.title,
                                scale: scale,
                                labelSizing: settingsStore.chipLabelSizing,
                                isFrontWindow: members.contains { projection.frontWindowChipIDs.contains($0.id) },
                                tooltipAnchor: visibleScreenRect(frame: pinnedFrames[bid], viewport: pinnedViewport),
                                onWindowTitleTooltipEvent: onWindowTitleTooltipEvent,
                                onDrag: pinnedDrag(bid),
                                badgeText: settingsStore.showsBadges ? badgeStore.badgesByBundleID[bid] : nil,
                                groupMembers: members,
                                isPinnedSlot: true,
                                isLaunching: isLaunching
                            )
                        } else {
                            LauncherChip(
                                bundleID: bid,
                                isRunning: runningApplicationStore.isRunning(bid),
                                isHidden: runningApplicationStore.isHidden(bid),
                                isLaunching: isLaunching,
                                scale: scale,
                                windowEntriesProvider: {
                                    WindowListMenuPlan.entries(
                                        snapshot: runtime.snapshot,
                                        bundleID: bid,
                                        fallbackTitle: AppDisplayNameResolver.displayName(for: bid)
                                    )
                                },
                                onActivateWindow: { runtime.activate(windowID: $0) },
                                membershipItems: LauncherMembershipItem.items(
                                    bundleID: bid,
                                    store: keptAppStore,
                                    pinnedSlotSettings: settingsStore
                                ),
                                badgeText: settingsStore.showsBadges ? badgeStore.badgesByBundleID[bid] : nil,
                                onDrag: pinnedDrag(bid),
                                onOpen: {
                                    runtime.openApplication(
                                        bid,
                                        toggleFrontWindow: $0 && settingsStore.minimizesFrontWindowOnClick
                                    )
                                }
                            )
                        }
                    }
                    .background { ChipAttentionBackground(phase: badgeStore.attentionByBundleID[bid]) }
                    .background(frameReader(id: bid, area: .pinned))
                }
            }
        }
        .compatLeadingScrollAnchor()
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .overlay(
            WheelScrollInterceptorRepresentable(wheelMultiplier: settingsStore.stripWheelSpeed.multiplier)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        )
        .coordinateSpace(name: StripDragArea.pinned)
        .onPreferenceChange(ChipFramePreferenceKey.self) { frames in
            HoverTrace.stripInput("pinFrames", surface: stripSurfaceID, changed: frames != pinnedFrames)
            pinnedFrames = frames
        }
        .background(ScreenRectReader { pinnedViewport = $0 })
        .overlay(alignment: .leading) { insertionMarker(for: .pinned) }
        .onDrop(of: [StripDragArea.pinned.contentType], delegate: dropDelegate(for: .pinned, projection: projection))
    }

    /// 현재 화면의 작업을 표시하며 화면 좌표·배지·빈 영역 메뉴를 연결.
    private func tasks(_ projection: StripProjection, buttons: StripButtons, width: CGFloat) -> some View {
        let layout = StripOverflowLayout(
            itemCount: buttons.tasks.count,
            availableWidth: width,
            itemWidth: taskSlot(combines: buttons.combines),
            menuWidth: height
        )
        return Group {
            if settingsStore.taskbarOverflowMode == .menu {
                HStack(spacing: 0) {
                    taskItems(
                        Array(buttons.tasks.prefix(layout.visibleCount)),
                        projection: projection,
                        buttons: buttons
                    )
                    Spacer(minLength: 0)
                    if layout.hiddenCount > 0 {
                        overflowMenu(
                            Array(buttons.tasks.suffix(layout.hiddenCount)),
                            buttons: buttons,
                            frontWindowChipIDs: projection.frontWindowChipIDs,
                            width: min(height, width)
                        )
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    taskItems(buttons.tasks, projection: projection, buttons: buttons)
                }
                .compatLeadingScrollAnchor()
            }
        }
        .frame(width: width, height: height)
        .contentShape(Rectangle())
        .overlay {
            if settingsStore.taskbarOverflowMode == .scroll {
                WheelScrollInterceptorRepresentable(wheelMultiplier: settingsStore.stripWheelSpeed.multiplier)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .coordinateSpace(name: StripDragArea.tasks)
        .onPreferenceChange(ChipFramePreferenceKey.self) { frames in
            HoverTrace.stripInput("chipFrames", surface: stripSurfaceID, changed: frames != taskFrames)
            if HoverTrace.widthProbesEnabled, let width = frames.values.first?.width,
                width != taskFrames.values.first?.width
            {
                HoverTrace.width("task:" + stripSurfaceID, width)
            }
            taskFrames = frames
        }
        .background(ScreenRectReader { taskViewport = $0 })
        .overlay(
            NativeMenuHost(
                popUpHandler: onRequestTaskbarMenu,
                shouldClaim: { pointer in
                    let local = CGPoint(x: pointer.x - taskViewport.minX, y: taskViewport.maxY - pointer.y)
                    return StripContextMenuZone.claims(
                        point: local,
                        chipFrames: Array(taskFrames.values),
                        bounds: CGRect(origin: .zero, size: taskViewport.size)
                    )
                }
            )
        )
        .overlay(alignment: .leading) { insertionMarker(for: .tasks) }
        .onDrop(
            of: [StripDragArea.tasks.contentType],
            delegate: dropDelegate(for: .tasks, projection: projection, combines: buttons.combines)
        )
    }

    private func taskItems(_ items: [StripItem], projection: StripProjection, buttons: StripButtons) -> some View {
        HStack(spacing: 0) {
            ForEach(items, id: \.id) { item in
                let members = buttons.members(of: item)
                let badgeOwner = item.bundleIdentifier.flatMap { bid in
                    projection.badgeEntryIDByBundle[bid] == item.id ? bid : nil
                }
                ChipView(
                    item: item,
                    labelTitle: projection.labelTitleByChipID[item.id] ?? item.title,
                    scale: scale,
                    labelSizing: settingsStore.chipLabelSizing,
                    isFrontWindow: projection.frontWindowChipIDs.contains(item.id)
                        || members.contains { projection.frontWindowChipIDs.contains($0.id) },
                    tooltipAnchor: visibleScreenRect(frame: taskFrames[item.id], viewport: taskViewport),
                    onWindowTitleTooltipEvent: onWindowTitleTooltipEvent,
                    onDrag: {
                        dragController.begin(
                            DragPayload(
                                area: .tasks,
                                id: item.id,
                                bundleID: item.bundleIdentifier ?? "",
                                item: item,
                                surface: stripSurfaceID,
                                allowsDisplayMove: members.count <= 1
                            )
                        )
                    },
                    badgeText: settingsStore.showsBadges ? badgeOwner.flatMap { badgeStore.badgesByBundleID[$0] } : nil,
                    groupMembers: members,
                    isLaunching: buttons.showsTaskLaunchFeedback(item, launchingBundleIDs: runtime.launchingBundleIDs)
                )
                .background {
                    ChipAttentionBackground(phase: badgeOwner.flatMap { badgeStore.attentionByBundleID[$0] })
                }
                .background(frameReader(id: item.id, area: .tasks))
            }
        }
    }

    private func overflowMenu(
        _ items: [StripItem],
        buttons: StripButtons,
        frontWindowChipIDs: Set<String>,
        width: CGFloat
    ) -> some View {
        StripOverflowMenuButton(scale: scale) {
            let menu = NSMenu()
            menu.autoenablesItems = false
            for item in items {
                let appName = item.bundleIdentifier.map(AppDisplayNameResolver.displayName(for:)) ?? item.appID
                let title = WindowDisplayTitle.resolve(
                    rawTitle: item.isAppLevelFallback ? nil : item.title,
                    fallbackName: appName
                )
                let status = runtime.optimisticStatesByWindowID[item.actionWindowID]?.status.rawValue ?? item.status
                let presentation = TaskTitlePresentation(
                    title: title,
                    status: status,
                    marksWindowState: settingsStore.marksWindowState
                )
                let members = buttons.members(of: item)
                let entry = ClosureMenuItem(members.count > 1 ? appName : presentation.text) {
                    runtime.activate(windowID: item.actionWindowID)
                }
                entry.isEnabled = !buttons.showsTaskLaunchFeedback(item, launchingBundleIDs: runtime.launchingBundleIDs)
                if members.count > 1 {
                    entry.submenu = AppMenuBuilder.groupedWindowsMenu(members: members, runtime: runtime)
                }
                let icon =
                    AppIconResolver.icon(
                        for: item.bundleIdentifier ?? item.appID,
                        points: 16,
                        displayScale: displayScale,
                        colorScheme: colorScheme,
                        allowsRendering: true
                    ).copy() as? NSImage
                icon?.size = NSSize(width: 16, height: 16)
                entry.image = icon
                entry.state =
                    frontWindowChipIDs.contains(item.id) || members.contains { frontWindowChipIDs.contains($0.id) }
                    ? .on : .off
                menu.addItem(entry)
            }
            return menu
        }
        .frame(width: width, height: height)
    }

    /// SwiftUI의 아래 방향 Y축을 화면 좌표로 바꾸고 스크롤 영역에 보이는 부분만 반환.
    private func visibleScreenRect(frame: CGRect?, viewport: CGRect) -> CGRect {
        guard let frame, !viewport.isEmpty else { return .zero }
        return CGRect(
            x: viewport.minX + frame.minX,
            y: viewport.maxY - frame.maxY,
            width: frame.width,
            height: frame.height
        ).intersection(viewport)
    }

    /// 드래그 영역의 로컬 좌표를 모아 재정렬 대상과 툴팁 앵커 계산에 제공.
    private func frameReader(id: String, area: StripDragArea) -> some View {
        GeometryReader { geometry in
            Color.clear.preference(key: ChipFramePreferenceKey.self, value: [id: geometry.frame(in: .named(area))])
        }
    }

    /// 현재 드래그와 일치하는 영역에만 삽입 위치 표시.
    @ViewBuilder
    private func insertionMarker(for area: StripDragArea) -> some View {
        if insertionArea == area, dragController.draggingPayload?.area == area, let insertionX {
            Rectangle().fill(Color.accentColor).frame(width: 2).offset(x: max(0, insertionX - 1)).allowsHitTesting(
                false
            )
        }
    }

    /// 영역과 앱 묶음 설정에 맞는 삽입 대상을 계산하고 유효한 드롭만 순서 저장소에 전달.
    private func dropDelegate(
        for area: StripDragArea,
        projection: StripProjection,
        combines: Bool = false
    ) -> StripReorderDrop {
        let ids = area == .tasks ? projection.liveOrderIDs : projection.pinnedBundleIDs
        let frames = area == .tasks ? taskFrames : pinnedFrames
        func target(at x: CGFloat) -> (id: String, after: Bool)? {
            StripBlockLanding.target(
                pointerX: x,
                frames: frames,
                draggedID: dragController.draggingPayload?.id,
                appKeyOf: projection.appKeyByChipID,
                groupTasksByApp: area == .tasks && (combines || settingsStore.groupTasksByApp)
            )
        }
        return StripReorderDrop(
            accepts: {
                guard let payload = dragController.draggingPayload, payload.area == area else { return false }
                if area == .pinned { return !settingsStore.pinnedAppOrderLocked }
                return payload.surface == stripSurfaceID || payload.allowsDisplayMove
            },
            update: { x in
                guard let x, let target = target(at: x), let frame = frames[target.id] else {
                    if insertionArea == area { insertionArea = nil }
                    return
                }
                insertionArea = area
                insertionX = target.after ? frame.maxX : frame.minX
            },
            commit: { x in
                dragController.drop(
                    in: area,
                    surface: stripSurfaceID,
                    displayUUID: displayUUID,
                    validIDs: ids,
                    pinnedOrderLocked: settingsStore.pinnedAppOrderLocked
                ) {
                    source in
                    guard let hit = target(at: x), source != hit.id else { return }
                    if area == .tasks {
                        stripOrderStore.reorder(
                            draggedID: source,
                            relativeTo: hit.id,
                            after: hit.after,
                            current: ids,
                            appKeyOf: projection.appKeyByChipID,
                            groupTasksByApp: combines || settingsStore.groupTasksByApp
                        )
                        HoverTrace.liveOrder(stripOrderStore.liveOrder)
                    } else {
                        keptAppStore.reorder(draggedID: source, relativeTo: hit.id, after: hit.after)
                    }
                }
            }
        )
    }

    /// 표시 필터와 무관한 전체 작업 목록을 저장 순서에 반영하고 필요할 때만 진단 샘플 생성.
    private func syncOrder(_ projection: StripProjection) {
        let sample =
            stripOrderStore.isInventoryLogEnabled
            ? InventoryOrderProjectionSample(
                currentLiveIDs: projection.liveOrderIDs,
                appKeyByChipID: projection.appKeyByChipID
            )
            : nil
        stripOrderStore.sync(
            current: projection.liveOrderIDs,
            appKeyOf: projection.appKeyByChipID,
            projectionSample: sample
        )
    }
}

private struct StripReorderDrop: DropDelegate {
    let accepts: () -> Bool
    let update: (CGFloat?) -> Void
    let commit: (CGFloat) -> Bool

    func validateDrop(info: DropInfo) -> Bool { accepts() }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        update(info.location.x)
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { update(nil) }
    func performDrop(info: DropInfo) -> Bool {
        update(nil)
        return commit(info.location.x)
    }
}

private struct StripOverflowMenuButton: NSViewRepresentable {
    let scale: CGFloat
    let builder: () -> NSMenu

    func makeNSView(context: Context) -> StripOverflowButton {
        let button = StripOverflowButton()
        button.isBordered = false
        button.bezelStyle = .regularSquare
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.setButtonType(.momentaryChange)
        button.focusRingType = .none
        button.target = button
        button.action = #selector(StripOverflowButton.openMenu)
        updateNSView(button, context: context)
        return button
    }

    func updateNSView(_ button: StripOverflowButton, context: Context) {
        let title = String(localized: "More windows")
        button.builder = builder
        button.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 16 * scale, weight: .semibold))
        button.setAccessibilityLabel(title)
        button.toolTip = title
    }
}

private final class StripOverflowButton: NSButton {
    var builder: (() -> NSMenu)?

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    @objc func openMenu() {
        guard let menu = builder?(), !menu.items.isEmpty else { return }
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.maxY), in: self)
    }
}
