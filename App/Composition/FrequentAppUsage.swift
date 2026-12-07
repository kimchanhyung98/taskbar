import Foundation

/// 일반 앱의 전면 전환을 주별로 합산하고 변경분을 한 번에 저장.
@MainActor
final class FrequentAppUsage {
    private struct Entry: Codable {
        var count: UInt32 = 0
        var lastUsed: Date = .distantPast
    }

    private typealias Weeks = [Int: [String: Entry]]
    static let storageKey = "startMenuFrequentAppWeeks"
    private let defaults: UserDefaults
    private var weeks: Weeks
    private var currentWeek: Int?
    private var previousApp: String?
    private(set) var hasChanges = false

    init(defaults: UserDefaults) {
        self.defaults = defaults
        weeks =
            defaults.data(forKey: Self.storageKey).flatMap {
                try? PropertyListDecoder().decode(Weeks.self, from: $0)
            } ?? [:]
    }

    func beginSession(frontmostApp: String?) {
        previousApp = frontmostApp
    }

    /// 실행 알림과 같은 앱의 창 전환을 제외하고 해당 주의 카운터 하나만 변경.
    func activate(_ id: String, at date: Date = Date()) {
        let week = retainCurrentWeeks(at: date)
        guard !id.isEmpty, id != previousApp else { return }
        previousApp = id
        var entry = weeks[week]?[id] ?? Entry()
        if entry.count < UInt32.max { entry.count += 1 }
        entry.lastUsed = date
        weeks[week, default: [:]][id] = entry
        hasChanges = true
    }

    /// 메뉴를 열 때만 네 주를 합산. 동률은 마지막 전환 시각, 번들 ID 순.
    func rankedIDs(at date: Date = Date()) -> [String] {
        _ = retainCurrentWeeks(at: date)
        var totals: [String: (count: UInt64, lastUsed: Date)] = [:]
        for bucket in weeks.values {
            for (id, entry) in bucket {
                var total = totals[id] ?? (0, .distantPast)
                total.count += UInt64(entry.count)
                total.lastUsed = max(total.lastUsed, entry.lastUsed)
                totals[id] = total
            }
        }
        return totals.filter { $0.value.count >= 2 }.sorted {
            if $0.value.count != $1.value.count { return $0.value.count > $1.value.count }
            if $0.value.lastUsed != $1.value.lastUsed { return $0.value.lastUsed > $1.value.lastUsed }
            return $0.key < $1.key
        }.map(\.key)
    }

    /// UTC 월요일을 경계로 이번 주와 지난 세 주만 보관. 시계가 되돌아가면 미래 주도 제외.
    private func retainCurrentWeeks(at date: Date) -> Int {
        let week = Int(floor((date.timeIntervalSince1970 + 3 * 86_400) / (7 * 86_400)))
        if week != currentWeek {
            currentWeek = week
            let retained = weeks.filter { (week - 3...week).contains($0.key) }
            if retained.count != weeks.count {
                weeks = retained
                hasChanges = true
            }
        }
        return week
    }

    /// 예약 시간 도달 또는 정상 종료 시 변경분 반영.
    func flush() {
        guard hasChanges else { return }
        if weeks.isEmpty {
            defaults.removeObject(forKey: Self.storageKey)
        } else if let data = try? PropertyListEncoder().encode(weeks) {
            defaults.set(data, forKey: Self.storageKey)
        } else {
            return
        }
        hasChanges = false
    }
}
