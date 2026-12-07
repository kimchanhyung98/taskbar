import Foundation

/// 보이는 작업표시줄에서 대상 앱을 순환 조회하고, 오래된 Dock 타일 캐시를 다시 구성.
enum BadgeReadPlan {
    static let defaultFullWalkInterval: TimeInterval = 10

    /// 앱 수가 늘어나도 한 번에 읽을 배지 수를 제한. 정렬된 ID를 마지막 조회 위치부터 순회.
    static func nextBatch(in sortedIDs: [String], after previous: String?) -> [String] {
        let count = min(sortedIDs.count, 4)
        guard count > 0 else { return [] }
        let start = previous.flatMap { last in sortedIDs.firstIndex { $0 > last } } ?? 0
        return (0..<count).map { sortedIDs[(start + $0) % sortedIDs.count] }
    }

    struct Input {
        var bundleIDs: [String]
        var taskbarVisible: Bool
        var hasCache: Bool
        var cacheAgeSeconds: TimeInterval
        var rewalkRequested: Bool
        var fullWalkInterval: TimeInterval = BadgeReadPlan.defaultFullWalkInterval
    }

    enum WalkReason: String, Equatable {
        case noCache
        case rewalkRequested
        case selfHealDue
    }

    enum Verdict: Equatable {
        case pause
        case fullWalk(WalkReason)
        case targeted([String])
    }

    /// 표시할 배지가 없으면 중단하고 캐시 부재·재조회 요청·만료 시에만 전체 Dock 타일 조회.
    static func verdict(_ input: Input) -> Verdict {
        if input.bundleIDs.isEmpty || !input.taskbarVisible { return .pause }
        if !input.hasCache { return .fullWalk(.noCache) }
        if input.rewalkRequested { return .fullWalk(.rewalkRequested) }
        if input.cacheAgeSeconds >= input.fullWalkInterval { return .fullWalk(.selfHealDue) }
        return .targeted(input.bundleIDs)
    }
}
