import Foundation

/// 전체 화면의 작업 순서를 기억. 고정 아이콘의 순서는 KeptAppStore가 별도 관리.
@MainActor
final class StripOrderStore: ObservableObject {
    @Published private(set) var liveOrder: [String] = []
    @Published private(set) var groupedLiveOrder: [String] = []
    @Published private(set) var stableKeptAppOrder: [String] = []

    private let orderKey = "stripLiveOrder"
    private let groupedOrderKey = "stripGroupedLiveOrder"
    private let bootKey = "stripLiveOrderBootTime"
    private let stableKeptOrderKey = "stripKeptAppOrderV1"
    private let bootTime: Int

    /// 잠시 사라진 슬롯은 유예 시간 동안 순서 계산의 기준점으로만 사용.
    private var absentSince: [String: Date] = [:]
    private static let rankRetentionGrace: TimeInterval = 5.0

    /// 창과 앱 대체 슬롯 사이의 전환도 같은 앱의 기존 위치를 계승.
    private var stickyAppKeys: [String: String] = [:]

    private let defaults: UserDefaults
    private let now: () -> Date
    private let stableKeptOrderProvider: () -> [String]
    private let inventoryLog: WindowInventoryAnomalyLog
    private var lastProjectionSample: InventoryOrderProjectionSample?

    var isInventoryLogEnabled: Bool { inventoryLog.isEnabled }

    /// 앱별 저장 순위는 유지하고 창별 순서는 동일한 부팅 세션에서만 복원.
    init(
        defaults: UserDefaults = .standard,
        now: @escaping () -> Date = Date.init,
        keptIDsProvider: @escaping () -> Set<String> = { [] },
        stableKeptOrderProvider: (() -> [String])? = nil,
        bootTimeProvider: () -> Int = StripOrderStore.bootTimeSeconds,
        inventoryLog: WindowInventoryAnomalyLog = WindowInventoryAnomalyLog()
    ) {
        self.defaults = defaults
        self.now = now
        self.stableKeptOrderProvider = stableKeptOrderProvider ?? { Array(keptIDsProvider()).sorted() }
        self.inventoryLog = inventoryLog
        bootTime = bootTimeProvider()

        let eligibleOrder = self.stableKeptOrderProvider()
        let eligible = Set(eligibleOrder)
        // 기존 앱 순위가 있으면 남은 앱을 보존하고 새 고정 앱만 끝에 추가.
        if defaults.object(forKey: stableKeptOrderKey) != nil {
            let stored = defaults.stringArray(forKey: stableKeptOrderKey) ?? []
            var cleaned = Self.cleanedStableOrder(stored, eligible: eligible)
            let known = Set(cleaned)
            cleaned.append(contentsOf: eligibleOrder.filter { !known.contains($0) })
            stableKeptAppOrder = cleaned
            if cleaned != stored { defaults.set(cleaned, forKey: stableKeptOrderKey) }
        } else {
            // 이전 앱 대체 슬롯의 순위로 초기 앱 순서를 구성하고 현재 고정 앱만 유지.
            let legacyApps = (defaults.stringArray(forKey: orderKey) ?? []).compactMap { id -> String? in
                guard id.hasPrefix("app-") else { return nil }
                return String(id.dropFirst(4))
            }
            stableKeptAppOrder = Self.cleanedStableOrder(legacyApps + eligibleOrder, eligible: eligible)
            defaults.set(stableKeptAppOrder, forKey: stableKeptOrderKey)
        }

        // WindowServer 식별자는 재부팅 후 재사용될 수 있으므로 같은 부팅 세션에서만 복원.
        if defaults.object(forKey: bootKey) != nil,
            defaults.integer(forKey: bootKey) == bootTime
        {
            liveOrder = defaults.stringArray(forKey: orderKey) ?? []
            groupedLiveOrder = defaults.stringArray(forKey: groupedOrderKey) ?? []
        } else {
            defaults.removeObject(forKey: groupedOrderKey)
        }
    }

    /// 재부팅 후에는 창 토큰 대신 앱별 순위를 이용.
    private var stableKeptRanks: [String: Int] {
        let eligible = Set(stableKeptOrderProvider())
        var ranks: [String: Int] = [:]
        for appKey in stableKeptAppOrder where eligible.contains(appKey) {
            ranks[appKey] = ranks.count
        }
        return ranks
    }

    /// 렌더링 중에는 저장소를 변경하지 않음.
    func reconciled(
        current: [String],
        appKeyOf: [String: String] = [:],
        groupTasksByApp: Bool = false
    ) -> [String] {
        var merged = stickyAppKeys
        merged.merge(appKeyOf) { _, new in new }
        let currentSet = Set(current)
        let anchors = absentRankAnchors(current: currentSet, now: now())
        let effectiveCurrent = current + anchors
        backfillPlaceholderAppKeys(&merged, ids: effectiveCurrent)
        var ordered = StripOrdering.reconcile(
            remembered: liveOrder,
            current: effectiveCurrent,
            appKeyOf: merged,
            stableKeptRanks: stableKeptRanks
        )
        if groupTasksByApp {
            ordered = groupedOrder(current: ordered, appKeyOf: merged)
        }
        let anchorSet = Set(anchors)
        return ordered.filter { !anchorSet.contains($0) }
    }

    /// 사라진 지 5초 이내인 작업을 표시하지 않는 순위 기준점으로 유지.
    private func absentRankAnchors(current: Set<String>, now: Date) -> [String] {
        liveOrder.filter { id in
            guard !current.contains(id) else { return false }
            guard let t = absentSince[id] else { return true }
            return now.timeIntervalSince(t) <= Self.rankRetentionGrace
        }
    }

    /// 스냅샷에서 사라진 앱 대체 슬롯도 ID에서 앱 키를 복원해 위치 계승에 사용.
    private func backfillPlaceholderAppKeys(_ map: inout [String: String], ids: [String]) {
        for id in ids where id.hasPrefix("app-") && map[id] == nil {
            map[id] = String(id.dropFirst(4))
        }
    }

    /// 여러 화면에서 같은 순서를 공유하도록 화면 필터 적용 전의 슬롯으로 갱신.
    func sync(
        current: [String],
        appKeyOf: [String: String] = [:],
        projectionSample: InventoryOrderProjectionSample? = nil
    ) {
        let now = self.now()
        if let projectionSample, projectionSample != lastProjectionSample {
            inventoryLog.record(
                .orderProjectionChanged(
                    projectionSample.payload(previousLiveIDs: lastProjectionSample?.currentLiveIDs ?? [])
                )
            )
            lastProjectionSample = projectionSample
        }
        syncStableKeptMembership()
        stickyAppKeys.merge(appKeyOf) { _, new in new }

        let currentSet = Set(current)

        // 다시 나타난 작업은 유예를 해제하고 처음 사라진 작업만 기준 시각 기록.
        for id in current { absentSince.removeValue(forKey: id) }
        for id in liveOrder where !currentSet.contains(id) && absentSince[id] == nil {
            absentSince[id] = now
        }
        let anchors = absentRankAnchors(current: currentSet, now: now)
        let effectiveCurrent = current + anchors
        backfillPlaceholderAppKeys(&stickyAppKeys, ids: effectiveCurrent)
        let expiredMemory = absentSince.filter {
            now.timeIntervalSince($0.value) > Self.rankRetentionGrace
        }
        let reconcileResult = StripOrdering.reconcileWithTrace(
            remembered: liveOrder,
            current: effectiveCurrent,
            appKeyOf: stickyAppKeys,
            stableKeptRanks: stableKeptRanks
        )
        let next = reconcileResult.order
        absentSince = absentSince.filter { now.timeIntervalSince($0.value) <= Self.rankRetentionGrace }
        for (chipID, since) in expiredMemory {
            inventoryLog.record(
                .orderMemoryDropped(
                    InventoryOrderMemoryDroppedPayload(
                        chipID: chipID,
                        appKey: stickyAppKeys[chipID],
                        previousIndex: liveOrder.firstIndex(of: chipID) ?? -1,
                        absentForMs: max(0, Int((now.timeIntervalSince(since) * 1_000).rounded()))
                    )
                )
            )
        }
        let currentSetForLog = Set(current)
        let visibleNextForLog = next.filter(currentSetForLog.contains)
        for placement in reconcileResult.placements where currentSetForLog.contains(placement.chipID) {
            inventoryLog.record(
                .orderChipPlaced(
                    InventoryOrderChipPlacedPayload(
                        chipID: placement.chipID,
                        appKey: stickyAppKeys[placement.chipID],
                        index: visibleNextForLog.firstIndex(of: placement.chipID) ?? placement.index,
                        reason: placement.reason.rawValue
                    )
                )
            )
        }
        if next != liveOrder {
            liveOrder = next
            updateStableKeptOrder(from: liveOrder)
            persistLiveOrder()
        } else {
            updateStableKeptOrder(from: liveOrder)
        }
        // 묶음 순서를 한 번 저장한 경우에만 별도로 동기화하여 일반 순서와 독립 유지.
        if !groupedLiveOrder.isEmpty {
            let groupedNext = groupedOrder(current: next, appKeyOf: stickyAppKeys)
            if groupedNext != groupedLiveOrder {
                groupedLiveOrder = groupedNext
                persistGroupedLiveOrder()
            }
        }

        let aliveKeys = currentSet.union(Set(liveOrder))
        stickyAppKeys = stickyAppKeys.filter { aliveKeys.contains($0.key) }
    }

    /// 일반 모드는 한 작업만, 묶음 모드는 앱 블록 또는 같은 앱 안의 작업 순서만 변경.
    func reorder(
        draggedID: String,
        relativeTo targetID: String,
        after: Bool,
        current: [String],
        appKeyOf: [String: String] = [:],
        groupTasksByApp: Bool = false
    ) {
        stickyAppKeys.merge(appKeyOf) { _, new in new }
        if groupTasksByApp {
            let anchors = absentRankAnchors(current: Set(current), now: now())
            let base = StripOrdering.reconcile(
                remembered: liveOrder,
                current: current + anchors,
                appKeyOf: stickyAppKeys,
                stableKeptRanks: stableKeptRanks
            )
            let grouped = groupedOrder(current: base, appKeyOf: stickyAppKeys)
            let next = StripOrdering.reorderingGrouped(
                grouped,
                move: draggedID,
                relativeTo: targetID,
                after: after,
                appKeyOf: stickyAppKeys
            )
            // 같은 위치에 놓은 경우 별도 묶음 순서를 새로 저장하지 않음.
            guard next != grouped else { return }
            groupedLiveOrder = next
            persistGroupedLiveOrder()
            return
        }
        let anchors = absentRankAnchors(current: Set(current), now: now())
        let base = StripOrdering.reconcile(
            remembered: liveOrder,
            current: current + anchors,
            appKeyOf: stickyAppKeys
        )
        let next = StripOrdering.reordering(base, move: draggedID, relativeTo: targetID, after: after)
        if next != liveOrder {
            liveOrder = next
            updateStableKeptOrder(from: next)
            persistLiveOrder()
        }
    }

    /// 별도 묶음 순서가 없으면 현재 일반 순서를 기준으로 앱별 인접 배치.
    private func groupedOrder(current: [String], appKeyOf: [String: String]) -> [String] {
        let remembered = groupedLiveOrder.isEmpty ? current : groupedLiveOrder
        return StripOrdering.groupingByApp(
            StripOrdering.reconcile(remembered: remembered, current: current, appKeyOf: appKeyOf),
            appKeyOf: appKeyOf
        )
    }

    /// 복원 가능한 묶음 작업 ID와 해당 부팅 시각을 함께 저장.
    private func persistGroupedLiveOrder() {
        defaults.set(StripOrdering.persistableLiveOrder(groupedLiveOrder), forKey: groupedOrderKey)
        defaults.set(bootTime, forKey: bootKey)
    }

    /// 복원 가능한 일반 작업 ID와 해당 부팅 시각을 함께 저장.
    private func persistLiveOrder() {
        defaults.set(StripOrdering.persistableLiveOrder(liveOrder), forKey: orderKey)
        defaults.set(bootTime, forKey: bootKey)
    }

    /// 현재 고정 앱 안에서 기존 앱 순위를 유지하고 새 앱만 끝에 추가.
    private func syncStableKeptMembership() {
        let eligibleOrder = stableKeptOrderProvider()
        let eligible = Set(eligibleOrder)
        var next = stableKeptAppOrder.filter(eligible.contains)
        let known = Set(next)
        next.append(contentsOf: eligibleOrder.filter { !known.contains($0) })
        guard next != stableKeptAppOrder else { return }
        stableKeptAppOrder = next
        defaults.set(next, forKey: stableKeptOrderKey)
    }

    /// 화면에 없는 앱의 자리는 보존하고 현재 작업이 있는 앱들의 순위만 변경.
    private func updateStableKeptOrder(from chipOrder: [String]) {
        syncStableKeptMembership()
        let eligible = Set(stableKeptOrderProvider())
        var seen = Set<String>()
        let visible = chipOrder.compactMap { id -> String? in
            guard let appKey = stickyAppKeys[id], eligible.contains(appKey), seen.insert(appKey).inserted else {
                return nil
            }
            return appKey
        }
        guard !visible.isEmpty else { return }
        let visibleSet = Set(visible)
        let slots = stableKeptAppOrder.indices.filter { visibleSet.contains(stableKeptAppOrder[$0]) }
        guard slots.count == visible.count else { return }
        var next = stableKeptAppOrder
        for (slot, appKey) in zip(slots, visible) { next[slot] = appKey }
        guard next != stableKeptAppOrder else { return }
        stableKeptAppOrder = next
        defaults.set(next, forKey: stableKeptOrderKey)
    }

    /// 저장 순서를 유지하면서 현재 목록에 없는 값과 중복 앱 키 제거.
    private static func cleanedStableOrder(_ values: [String], eligible: Set<String>) -> [String] {
        var seen = Set<String>()
        return values.filter { eligible.contains($0) && seen.insert($0).inserted }
    }

    /// 창 ID의 재부팅 후 재사용을 구분할 시스템 부팅 시각 조회.
    private nonisolated static func bootTimeSeconds() -> Int {
        var tv = timeval()
        var size = MemoryLayout<timeval>.stride
        return sysctlbyname("kern.boottime", &tv, &size, nil, 0) == 0 ? Int(tv.tv_sec) : 0
    }
}
