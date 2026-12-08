import Foundation

/// 표시할 창이 없는 프로세스에서 번들당 최대 한 개의 앱 대체 항목 생성.
enum AppFallbackChipDecision {
    struct Process: Equatable {
        let pid: pid_t
        let bundleID: String?
        let appName: String
        let hasSeats: Bool
        let isFrontmost: Bool
    }

    struct Fallback: Equatable {
        let pid: pid_t
        let windowID: String
    }

    private enum GroupKey: Hashable {
        case bundle(String)
        case unbundled(pid_t)
    }

    /// 번들이 없는 앱은 PID로 구분하고 결과는 대표 프로세스의 입력 순서를 유지.
    static func fallbacks(for processes: [Process]) -> [Fallback] {
        var grouped: [GroupKey: [(index: Int, process: Process)]] = [:]
        for (index, process) in processes.enumerated() {
            let key = process.bundleID.map(GroupKey.bundle) ?? .unbundled(process.pid)
            grouped[key, default: []].append((index, process))
        }

        return grouped.compactMap { key, members -> (index: Int, fallback: Fallback)? in
            // 그룹에 실제 창이 하나라도 있으면 앱 대체 항목 생성을 생략.
            guard !members.contains(where: { $0.process.hasSeats }) else { return nil }
            // 그룹의 마지막 전면 프로세스를 우선하고, 없으면 마지막 프로세스를 사용.
            guard let representative = members.last(where: { $0.process.isFrontmost }) ?? members.last else {
                return nil
            }
            let windowID: String
            switch key {
            case .bundle(let bundleID):
                windowID = "app-\(bundleID)"
            case .unbundled(let pid):
                windowID = "app-unbundled-\(pid)"
            }
            return (representative.index, Fallback(pid: representative.process.pid, windowID: windowID))
        }
        .sorted { $0.index < $1.index }
        .map(\.fallback)
    }
}
