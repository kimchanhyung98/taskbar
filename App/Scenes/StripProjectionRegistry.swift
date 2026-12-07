import Foundation

/// 화면별 표시 결과를 잠금 아래 보관하여 진단 조회와 UI 갱신 간 일관성 유지.
final class StripProjectionRegistry {
    struct Record {
        let projection: StripProjection
        let buttons: StripButtons
        let displayUUID: String?

        /// 진단 보고서를 요청할 때만 각 창을 표시하는 작업 버튼의 위치 계산.
        func taskPositions() -> [String: Int] {
            let pins = projection.pinnedBundleIDs
            var result: [String: Int] = [:]
            for (index, id) in pins.enumerated() {
                for member in buttons.membersByApp[id] ?? [] { result[member.id] = index }
            }
            for (index, task) in buttons.tasks.enumerated() {
                let position = pins.count + index
                result[task.id] = position
                for member in buttons.members(of: task) { result[member.id] = position }
            }
            return result
        }
    }

    static let shared = StripProjectionRegistry()
    private let lock = NSLock()
    private var records: [String: Record] = [:]

    func store(_ projection: StripProjection, buttons: StripButtons, surface: String, displayUUID: String?) {
        lock.lock()
        records[surface] = Record(projection: projection, buttons: buttons, displayUUID: displayUUID)
        lock.unlock()
    }

    func remove(surface: String) {
        lock.lock()
        records.removeValue(forKey: surface)
        lock.unlock()
    }

    func snapshot() -> [String: Record] {
        lock.lock()
        defer { lock.unlock() }
        return records
    }

    /// 표시 목록에서 제외된 창의 사유를 화면·데스크톱·앱 대표 항목 순서로 판별.
    static func exclusion(token: String, cgID: UInt32, bundleID: String?, in projection: StripProjection) -> String {
        if projection.otherDisplayIDs.contains(token) { return "otherDisplay" }
        if projection.otherDesktopIDs.contains(token) { return "otherDesktop" }
        if projection.snapshotItems.contains(where: { $0.bundleIdentifier == bundleID && $0.isAppLevelFallback }) {
            return "appLevelFallback"
        }
        return "unknown"
    }
}
