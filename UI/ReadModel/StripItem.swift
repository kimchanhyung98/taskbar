import CoreGraphics
import Foundation

enum WindowDisplayTitle {
    /// 비어 있거나 공백뿐인 창 제목은 앱 표시 이름으로 대체.
    static func resolve(rawTitle: String?, fallbackName: String) -> String {
        rawTitle.flatMap { title in
            title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : title
        } ?? fallbackName
    }

    /// 카드에 표시할 때만 마지막 구분 기호와 앱 이름을 제거.
    static func trimmingAppNameSuffix(_ title: String, appName: String) -> String {
        let app = appName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !app.isEmpty, title.hasSuffix(app), title != app else { return title }

        var head = Substring(title).dropLast(app.count)
        // 제목에 여러 구분 기호가 있으면 마지막 하나만 제거.
        guard let separator = separators.first(where: { head.hasSuffix($0) }) else { return title }
        head = head.dropLast(separator.count)

        let remainder = head.trimmingCharacters(in: .whitespacesAndNewlines)
        return remainder.isEmpty ? title : remainder
    }

    /// 공백을 포함한 구분 기호부터 확인.
    private static let separators = [" - ", " — ", " – ", " | ", " · ", "-", "—", "–", "|"]
}

struct TaskTitlePresentation: Equatable {
    let text: String
    let isDimmed: Bool

    /// 상태 표시 설정이 켜진 경우에만 숨김·최소화 제목에 괄호와 흐림 적용.
    init(title: String, status: String, marksWindowState: Bool) {
        switch marksWindowState ? status : nil {
        case WindowStatus.hidden.rawValue:
            text = "(\(title))"
            isDimmed = true
        case WindowStatus.minimized.rawValue:
            text = "[\(title)]"
            isDimmed = true
        default:
            text = title
            isDimmed = false
        }
    }
}

struct StripItem: Hashable {
    let id: String
    let title: String
    let status: String
    let appID: String
    let bundleIdentifier: String?
    let sameAppCardCount: Int
    let isAppLevelFallback: Bool
    let canMinimize: Bool
    let canHide: Bool
    let canClose: Bool
    let isOnDesktop: Bool
    /// 현재 대표 창의 WindowServer ID. 저장하거나 칩 식별자로 사용하지 않는 관측값.
    let cgWindowID: CGWindowID?
    /// 조회 가능한 경우 대표 창의 화면 좌표 영역.
    let bounds: CGRect?
    /// 현재 대표 창의 프로세스 ID.
    let pid: Int32
    /// 대표 창이 속한 화면의 관측 식별자. 알 수 없으면 nil.
    let displayUUID: String?
    /// 활성화·최소화와 낙관적 상태 갱신의 대상이 되는 대표 탭.
    let actionWindowID: String
    /// 그룹 닫기 대상인 실제 창 ID.
    let memberWindowIDs: [String]

    var isMinimizedOrHidden: Bool {
        status == WindowStatus.minimized.rawValue || status == WindowStatus.hidden.rawValue
    }

    /// 비어 있지 않은 네이티브 탭 그룹에서 안정적인 슬롯 ID와 현재 대표 창을 함께 투영.
    init(members: [WindowRecord], sameAppCardCount: Int = 1) {
        // 탭 전환이나 멤버 교체로 작업 슬롯의 ID가 바뀌지 않도록 그룹 토큰을 사용.
        let anchor = members.min { ($0.cgWindowID ?? .max) < ($1.cgWindowID ?? .max) } ?? members[0]
        let token = members[0].groupID
        // AX는 비활성 탭을 최소화로 보고하므로 현재 포커스, 보이는 탭, 안정적인 기준 창 순으로 선택.
        let representative =
            members.first { $0.status == .active }
            ?? members.first { $0.status != .minimized && $0.status != .hidden }
            ?? anchor

        self.id = token
        self.actionWindowID = representative.id.rawValue
        self.memberWindowIDs = members.map(\.id.rawValue)
        self.title = representative.title
        self.status = representative.status.rawValue
        self.appID = representative.appID.rawValue
        self.bundleIdentifier = representative.bundleIdentifier
        self.sameAppCardCount = sameAppCardCount
        self.isAppLevelFallback = token.hasPrefix("app-")
        self.canMinimize = self.isAppLevelFallback == false
        self.canHide = true
        self.canClose = self.isAppLevelFallback == false
        self.isOnDesktop = representative.isOnDesktop
        self.cgWindowID = representative.cgWindowID
        self.bounds = representative.bounds
        self.pid = representative.pid
        self.displayUUID = representative.displayUUID
    }

    init(record: WindowRecord, sameAppCardCount: Int = 1) {
        self.init(members: [record], sameAppCardCount: sameAppCardCount)
    }

    /// 스냅샷 순서를 유지하면서 실제 창의 탭 그룹을 하나의 표시 슬롯으로 병합.
    static func items(from snapshot: DockSnapshot) -> [StripItem] {
        let records = snapshot.orderedWindowIDs.compactMap { snapshot.windows[$0] }

        // 스냅샷의 처음 등장 순서를 유지하며 같은 탭 그룹을 한 슬롯에 표시.
        var slots: [[WindowRecord]] = []
        var slotIndexByKey: [String: Int] = [:]
        for record in records {
            let key = tabGroupKey(for: record)
            if let key, let idx = slotIndexByKey[key] {
                slots[idx].append(record)
            } else {
                if let key { slotIndexByKey[key] = slots.count }
                slots.append([record])
            }
        }

        let countByApp = Dictionary(grouping: slots) { appGroupingKey(for: $0[0]) }
            .mapValues(\.count)

        return slots.map { members in
            StripItem(members: members, sameAppCardCount: countByApp[appGroupingKey(for: members[0])] ?? 1)
        }
    }

    /// 대표 창 검증에 필요한 첫 일치 슬롯만 구성. 다른 그룹과 앱별 카드 수는 계산하지 않음.
    static func members(ofSlotID slotID: String, in snapshot: DockSnapshot) -> [WindowRecord] {
        var members: [WindowRecord] = []
        for id in snapshot.orderedWindowIDs {
            guard let record = snapshot.windows[id], record.groupID == slotID else { continue }
            if tabGroupKey(for: record) == nil {
                // CG ID가 없는 항목은 독립 슬롯이므로 먼저 등장한 경우 그 항목만 선택.
                if members.isEmpty { return [record] }
            } else {
                members.append(record)
            }
        }
        return members
    }

    private static func appGroupingKey(for record: WindowRecord) -> String {
        record.bundleIdentifier ?? record.appID.rawValue
    }

    /// 창 ID가 없는 앱 항목은 탭 그룹에서 제외.
    private static func tabGroupKey(for record: WindowRecord) -> String? {
        guard record.cgWindowID != nil else { return nil }
        return record.groupID
    }
}

/// 최소화와 숨김 상태의 슬롯 수명은 스냅샷이 관리하고, 이 계층은 표시 순서만 계산.
enum StripOrdering {
    enum PlacementReason: String, Codable, Equatable {
        case sameAppSibling
        case stableKeptRank
        case tail
    }

    struct Placement: Equatable {
        let chipID: String
        let index: Int
        let reason: PlacementReason
    }

    struct ReconcileResult: Equatable {
        let order: [String]
        let placements: [Placement]
    }

    /// 기존 슬롯의 상대 순서를 보존하고 새 창은 같은 앱의 마지막 슬롯 뒤에 삽입.
    /// 같은 앱의 카드가 없으면 고정 앱 순위를 적용하고, 순위도 없으면 끝에 추가.
    static func reconcile(
        remembered: [String],
        current: [String],
        appKeyOf: [String: String] = [:],
        stableKeptRanks: [String: Int] = [:]
    ) -> [String] {
        reconcileWithTrace(
            remembered: remembered,
            current: current,
            appKeyOf: appKeyOf,
            stableKeptRanks: stableKeptRanks
        ).order
    }

    /// 기존 상대 순서를 보존하고 새 슬롯의 삽입 위치와 근거를 함께 반환.
    static func reconcileWithTrace(
        remembered: [String],
        current: [String],
        appKeyOf: [String: String] = [:],
        stableKeptRanks: [String: Int] = [:]
    ) -> ReconcileResult {
        let currentSet = Set(current)
        let rememberedSet = Set(remembered)
        var result = remembered.filter { currentSet.contains($0) }
        var placements: [Placement] = []
        func rank(_ id: String) -> Int? { appKeyOf[id].flatMap { stableKeptRanks[$0] } }
        // 새 카드는 같은 앱의 카드 뒤, 고정 순위, 끝 순서로 배치.
        for id in current where !rememberedSet.contains(id) {
            let app = appKeyOf[id]
            if let app, let pos = result.lastIndex(where: { appKeyOf[$0] == app }) {
                result.insert(id, at: pos + 1)
                placements.append(Placement(chipID: id, index: pos + 1, reason: .sameAppSibling))
            } else if let app, let myRank = stableKeptRanks[app] {
                let index = stableKeptInsertIndex(
                    in: result,
                    myRank: myRank,
                    rank: rank
                )
                result.insert(id, at: index)
                placements.append(Placement(chipID: id, index: index, reason: .stableKeptRank))
            } else {
                result.append(id)
                placements.append(Placement(chipID: id, index: result.count - 1, reason: .tail))
            }
        }
        return ReconcileResult(order: result, placements: placements)
    }

    /// 저장된 순위를 기준으로 기존 슬롯 사이에 삽입할 위치를 결정.
    /// 순위가 있는 카드가 하나도 없으면 맨 앞에 배치.
    private static func stableKeptInsertIndex(
        in result: [String],
        myRank: Int,
        rank: (String) -> Int?
    ) -> Int {
        if let pos = result.lastIndex(where: { rank($0).map { $0 <= myRank } ?? false }) {
            return pos + 1
        }
        if let pos = result.firstIndex(where: { rank($0).map { $0 > myRank } ?? false }) {
            return pos
        }
        return 0
    }

    /// 대상 슬롯의 바로 앞이나 뒤로 이동.
    static func reordering(
        _ order: [String],
        move draggedID: String,
        relativeTo targetID: String,
        after: Bool
    ) -> [String] {
        guard draggedID != targetID, order.contains(draggedID), order.contains(targetID) else { return order }
        var result = order
        result.removeAll { $0 == draggedID }
        guard let t = result.firstIndex(of: targetID) else { return order }
        result.insert(draggedID, at: after ? t + 1 : t)
        return result
    }

    /// 앱의 첫 등장 순서와 앱 내부 순서를 보존한 채 같은 앱 슬롯을 연속 배치.
    static func groupingByApp(_ order: [String], appKeyOf: [String: String]) -> [String] {
        var groups: [[String]] = []
        var groupIndexByApp: [String: Int] = [:]
        for id in order {
            if let app = appKeyOf[id] {
                if let index = groupIndexByApp[app] {
                    groups[index].append(id)
                } else {
                    groupIndexByApp[app] = groups.count
                    groups.append([id])
                }
            } else {
                groups.append([id])
            }
        }
        return groups.flatMap { $0 }
    }

    /// 같은 앱 내부에서는 슬롯만, 다른 앱으로 이동할 때는 앱 묶음 전체 재배치.
    static func reorderingGrouped(
        _ order: [String],
        move draggedID: String,
        relativeTo targetID: String,
        after: Bool,
        appKeyOf: [String: String]
    ) -> [String] {
        guard draggedID != targetID, order.contains(draggedID), order.contains(targetID) else { return order }
        let grouped = groupingByApp(order, appKeyOf: appKeyOf)
        let sourceApp = appKeyOf[draggedID]
        let targetApp = appKeyOf[targetID]
        if let sourceApp, sourceApp == targetApp {
            return reordering(grouped, move: draggedID, relativeTo: targetID, after: after)
        }
        let moved = grouped.filter { id in
            sourceApp.map { appKeyOf[id] == $0 } ?? (id == draggedID)
        }
        let movedIDs = Set(moved)
        var result = grouped.filter { !movedIDs.contains($0) }
        let targetIndices = result.indices.filter { index in
            targetApp.map { appKeyOf[result[index]] == $0 } ?? (result[index] == targetID)
        }
        guard let index = after ? targetIndices.last : targetIndices.first else { return order }
        result.insert(contentsOf: moved, at: after ? index + 1 : index)
        return result
    }

    /// 앱 대체 항목이 실제 창으로 바뀔 때 기존 위치를 계승.
    static func substituting(_ order: [String], oldID: String, newID: String) -> [String] {
        guard order.contains(oldID), !order.contains(newID) else { return order }
        return order.map { $0 == oldID ? newID : $0 }
    }

    /// 재시작 후에도 같은 슬롯을 가리키는 토큰만 저장.
    static func persistableLiveOrder(_ order: [String]) -> [String] {
        order.filter { id in
            (id.hasPrefix("tabgrp-") && id.count > "tabgrp-".count)
                || (id.hasPrefix("app-") && id.count > "app-".count)
        }
    }
}
