import Foundation

/// 짧은 시간 반복해서 바뀌는 창 제목은 작업표시줄에만 잠시 고정.
/// 실제 창 식별, 호버 설명, 메뉴에는 최신 원본 제목을 유지.
struct WindowTitleSettle {
    struct Policy: Equatable {
        /// 제목 변경 횟수를 셀 최근 구간.
        var memoryWindow: TimeInterval = 6
        /// 구간 내 즉시 표시할 변경 횟수. 다음 변경부터 이전 제목 유지.
        var flipThreshold: Int = 3
        /// 마지막 원본 제목 변경 이후 고정을 풀기까지 걸리는 시간.
        var quietInterval: TimeInterval = 2
    }

    private struct Entry {
        var displayed: String
        var raw: String
        var lastChangeAt: TimeInterval
        var changeTimes: [TimeInterval]
    }

    let policy: Policy
    private var entries: [String: Entry] = [:]

    init(policy: Policy = Policy()) {
        self.policy = policy
    }

    /// 사라진 창은 잊고 새 창은 즉시 표시하며, 고정한 제목만 반환.
    mutating func observe(rawTitles: [String: String], now: TimeInterval) -> [String: String] {
        entries = entries.filter { rawTitles[$0.key] != nil }
        var held: [String: String] = [:]
        for (id, raw) in rawTitles {
            guard var entry = entries[id] else {
                entries[id] = Entry(displayed: raw, raw: raw, lastChangeAt: now, changeTimes: [])
                continue
            }
            if raw != entry.raw {
                entry.raw = raw
                entry.lastChangeAt = now
                // 기본 정책에서는 최근 6초의 네 번째 변경부터 표시를 보류.
                entry.changeTimes.removeAll { $0 < now - policy.memoryWindow }
                entry.changeTimes.append(now)
                if entry.changeTimes.count <= policy.flipThreshold { entry.displayed = raw }
            } else if entry.displayed != raw, now - entry.lastChangeAt >= policy.quietInterval {
                entry.displayed = raw
            }
            entries[id] = entry
            if entry.displayed != entry.raw { held[id] = entry.displayed }
        }
        return held
    }

    /// 제목이 고정된 창 중 가장 먼저 고정을 풀 수 있는 시각. 해당 시각에 다시 관측.
    var nextReleaseAt: TimeInterval? {
        entries.values
            .filter { $0.displayed != $0.raw }
            .map { $0.lastChangeAt + policy.quietInterval }
            .min()
    }
}
