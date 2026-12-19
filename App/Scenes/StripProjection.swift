import Foundation

/// 고정 앱이 많아도 작업 영역을 확보하고, 가운데 정렬에서는 실제 버튼이 차지하는 폭만 사용.
struct StripAreaWidths {
    let pinned: CGFloat
    let tasks: CGFloat
    let sideMargin: CGFloat

    init(
        alignment: TaskbarAlignment,
        overflowMode: TaskbarOverflowMode,
        barWidth: CGFloat,
        barHeight: CGFloat,
        pinnedCount: Int,
        taskCount: Int,
        taskSlot: CGFloat
    ) {
        let available = max(0, barWidth - barHeight)
        var reserved = taskCount > 0 ? taskSlot : 0
        if overflowMode == .menu && taskCount > 1 { reserved += barHeight }
        pinned = min(available - min(available / 2, reserved), CGFloat(pinnedCount) * barHeight)
        let remaining = available - pinned
        tasks = alignment == .center ? min(remaining, CGFloat(taskCount) * taskSlot) : remaining
        sideMargin = (remaining - tasks) / 2
    }
}

/// 현재 화면과 데스크톱에 표시할 창만 결합. 저장된 창 순서와 고정 위치 유지.
struct StripButtons {
    let combines: Bool
    let tasks: [StripItem]
    let membersByApp: [String: [StripItem]]

    static func shouldCombine(
        mode: TaskbarCombineMode,
        taskCount: Int,
        taskAreaWidth: CGFloat,
        taskSlot: CGFloat
    ) -> Bool {
        switch mode {
        case .always: return true
        case .never: return false
        case .whenFull: return CGFloat(taskCount) * taskSlot > taskAreaWidth
        }
    }

    init(projection: StripProjection, mode: TaskbarCombineMode, taskAreaWidth: CGFloat, taskSlot: CGFloat) {
        combines = Self.shouldCombine(
            mode: mode,
            taskCount: projection.tasks.count,
            taskAreaWidth: taskAreaWidth,
            taskSlot: taskSlot
        )
        guard combines else {
            tasks = projection.tasks
            membersByApp = [:]
            return
        }
        membersByApp = Dictionary(grouping: projection.tasks) { $0.bundleIdentifier ?? $0.appID }
        var represented = Set(projection.pinnedBundleIDs)
        tasks = projection.tasks.filter { represented.insert($0.bundleIdentifier ?? $0.appID).inserted }
    }

    func members(of item: StripItem) -> [StripItem] {
        membersByApp[item.bundleIdentifier ?? item.appID] ?? []
    }

    /// 현재 작업표시줄에 해당 앱의 실제 창이 없고 실행을 기다릴 때만 고정 아이콘에 대기 표시.
    func showsPinnedLaunchFeedback(_ bundleID: String, launchingBundleIDs: Set<String>) -> Bool {
        guard launchingBundleIDs.contains(bundleID) else { return false }
        let candidates = membersByApp[bundleID] ?? tasks
        return !candidates.contains { ($0.bundleIdentifier ?? $0.appID) == bundleID && !$0.isAppLevelFallback }
    }

    /// 결합되지 않은 작업과 더보기 메뉴에서도 창이 없는 동안만 다시 열기를 막는다.
    func showsTaskLaunchFeedback(_ item: StripItem, launchingBundleIDs: Set<String>) -> Bool {
        LaunchGateDecision.isPendingFallback(windowID: item.actionWindowID, launchingBundleIDs: launchingBundleIDs)
            && members(of: item).count <= 1
    }
}

struct StripOverflowLayout: Equatable {
    let visibleCount: Int
    let hiddenCount: Int

    init(itemCount: Int, availableWidth: CGFloat, itemWidth: CGFloat, menuWidth: CGFloat) {
        let count = max(0, itemCount)
        let width = availableWidth.isFinite ? max(0, availableWidth) : 0
        guard itemWidth.isFinite, itemWidth > 0 else {
            visibleCount = 0
            hiddenCount = count
            return
        }
        if CGFloat(count) * itemWidth <= width {
            visibleCount = count
        } else {
            let reserved = menuWidth.isFinite ? max(0, menuWidth) : width
            let capacity = min(CGFloat(count), max(0, width - reserved) / itemWidth)
            visibleCount = Int(capacity.rounded(.down))
        }
        hiddenCount = count - visibleCount
    }
}

/// 화면별 작업을 걸러도 정렬 저장소에는 항상 모든 화면의 작업 순서를 전달.
struct StripProjection {
    let pinnedBundleIDs: [String]
    let snapshotItems: [StripItem]
    let tasks: [StripItem]
    let liveOrderIDs: [String]
    let appKeyByChipID: [String: String]
    let otherDisplayIDs: Set<String>
    let otherDesktopIDs: Set<String>
    let labelTitleByChipID: [String: String]
    let badgeEntryIDByBundle: [String: String]
    let frontWindowChipIDs: Set<String>

    /// 전체 순서를 먼저 확정한 뒤 화면·데스크톱 필터와 표시용 제목·배지 대상 계산.
    init(
        snapshotItems: [StripItem],
        pinnedBundleIDs: [String],
        displayFilter: StripDisplayFilter,
        hiddenDesktopWindowIDs: Set<String> = [],
        noWindowHome: [String: String],
        heldTitles: [String: String],
        frontWindowChipIDs: Set<String>,
        order: ([String], [String: String]) -> [String],
        displayName: (String) -> String
    ) {
        self.snapshotItems = snapshotItems
        self.pinnedBundleIDs = pinnedBundleIDs
        self.frontWindowChipIDs = frontWindowChipIDs
        let pinned = Set(pinnedBundleIDs)
        var seen = Set<String>()
        let live = snapshotItems.filter { item in
            guard seen.insert(item.id).inserted else { return false }
            return !item.isAppLevelFallback || !FinderTaskbarPolicy.isFinder(item.bundleIdentifier)
        }
        liveOrderIDs = live.map(\.id)
        appKeyByChipID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0.bundleIdentifier ?? $0.appID) })
        let byID = Dictionary(uniqueKeysWithValues: live.map { ($0.id, $0) })
        let ordered = order(liveOrderIDs, appKeyByChipID).compactMap { byID[$0] }
        var otherDisplay: Set<String> = []
        var otherDesktop: Set<String> = []
        tasks = ordered.filter { item in
            let home = item.bundleIdentifier.flatMap { noWindowHome[$0] } ?? item.displayUUID
            guard
                displayFilter.shows(
                    item.isAppLevelFallback
                        ? .runningWithoutWindow(displayUUID: home) : .window(displayUUID: item.displayUUID)
                )
            else {
                otherDisplay.insert(item.id)
                return false
            }
            // 창 없는 앱 대표 항목은 다른 데스크톱의 창 필터 대상에서 제외.
            if !item.isAppLevelFallback && hiddenDesktopWindowIDs.contains(item.id) {
                otherDesktop.insert(item.id)
                return false
            }
            return true
        }
        otherDisplayIDs = otherDisplay
        otherDesktopIDs = otherDesktop

        var groups: [String: [(id: String, title: String)]] = [:]
        var badges: [String: String] = [:]
        for item in tasks {
            let name = item.bundleIdentifier.map(displayName) ?? item.appID
            let raw = item.isAppLevelFallback ? name : heldTitles[item.id] ?? item.title
            let title = WindowDisplayTitle.resolve(rawTitle: raw, fallbackName: name)
            let label = WindowDisplayTitle.trimmingAppNameSuffix(title, appName: name)
            groups[item.bundleIdentifier ?? item.appID, default: []].append((item.id, label))
            // 고정 앱은 런처에, 나머지 앱은 첫 표시 작업에만 배지 배정.
            if let id = item.bundleIdentifier, !pinned.contains(id), badges[id] == nil {
                badges[id] = item.id
            }
        }
        var labels: [String: String] = [:]
        for group in groups.values {
            let trimmed = StripSharedAffixTrim.trimmingSharedAffixes(group.map(\.title))
            for (item, label) in zip(group, trimmed) { labels[item.id] = label }
        }
        labelTitleByChipID = labels
        badgeEntryIDByBundle = badges
    }
}
