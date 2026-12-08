import Foundation

/// DOCK_CLICK_TRACE=1일 때 작업표시줄 클릭부터 창 동작 완료까지 걸린 시간을 로컬 JSONL로 기록.
/// 스레드 간 단계는 창 ID로 연결하므로 같은 창의 겹치는 클릭은 가장 최근 시작 시각을 기준으로 집계.
enum ClickLatencyTrace {
    static let isEnabled = DebugSwitch.clickTrace.isEnabled(in: ProcessInfo.processInfo.environment)

    /// 클릭 당시 계획한 동작과 스냅샷의 창 상태를 기준점으로 기록.
    static func begin(windowID: String, kind: String, status: String, bundleID: String?) {
        guard isEnabled else { return }
        runtime.begin(
            windowID: windowID,
            kind: kind,
            status: status,
            bundleID: bundleID,
            at: ProcessInfo.processInfo.systemUptime
        )
    }

    /// 핸들 탐색 경로 등 중간 단계와 세부 결과를 현재 창의 측정에 추가.
    static func mark(windowID: String?, _ stage: String, detail: String? = nil) {
        guard isEnabled, let windowID else { return }
        runtime.mark(
            windowID: windowID,
            stage: stage,
            detail: detail,
            at: ProcessInfo.processInfo.systemUptime
        )
    }

    /// 실제 창 동작의 성공 여부와 총 경과 시간으로 측정 종료.
    static func end(windowID: String?, success: Bool) {
        guard isEnabled, let windowID else { return }
        runtime.end(
            windowID: windowID,
            success: success,
            at: ProcessInfo.processInfo.systemUptime
        )
    }

    private static let runtime = Runtime()

    /// 세션 변경과 파일 쓰기를 같은 직렬 큐에서 수행.
    private final class Runtime: @unchecked Sendable {
        private let queue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).click-latency-trace")
        private var sessions: [String: Session] = [:]

        private struct Session {
            let windowID: String
            let kind: String
            let status: String
            let bundleID: String?
            let startedAt: TimeInterval
            var stages: [(String, TimeInterval, String?)] = []
        }

        func begin(windowID: String, kind: String, status: String, bundleID: String?, at: TimeInterval) {
            queue.async { [self] in
                sessions[windowID] = Session(
                    windowID: windowID,
                    kind: kind,
                    status: status,
                    bundleID: bundleID,
                    startedAt: at
                )
            }
        }

        func mark(windowID: String, stage: String, detail: String?, at: TimeInterval) {
            queue.async { [self] in
                sessions[windowID]?.stages.append((stage, at, detail))
            }
        }

        func end(windowID: String, success: Bool, at: TimeInterval) {
            queue.async { [self] in
                guard let session = sessions.removeValue(forKey: windowID) else { return }
                append(line: line(for: session, success: success, endedAt: at))
            }
        }

        /// 시작 시각을 기준으로 경과 시간을 밀리초로 환산해 클릭당 한 줄로 직렬화.
        private func line(for session: Session, success: Bool, endedAt: TimeInterval) -> String {
            func ms(_ t: TimeInterval) -> Double { ((t - session.startedAt) * 1000 * 100).rounded() / 100 }
            var fields: [String] = [
                "\"kind\":\(quote(session.kind))",
                "\"status\":\(quote(session.status))",
                "\"bundleID\":\(session.bundleID.map(quote) ?? "null")",
                "\"success\":\(success)",
                "\"totalMs\":\(ms(endedAt))",
            ]
            for (stage, at, detail) in session.stages {
                fields.append("\"\(stage)Ms\":\(ms(at))")
                if let detail { fields.append("\"\(stage)Detail\":\(quote(detail))") }
            }
            return "{\(fields.joined(separator: ","))}"
        }

        private func quote(_ value: String) -> String {
            let escaped =
                value
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }

        private lazy var fileURL: URL? = {
            let fm = FileManager.default
            guard let base = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
            let dir = base.appendingPathComponent("Logs/\(TaskbarIdentity.bundleID)", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("click-latency.jsonl")
        }()

        /// 첫 기록은 파일을 만들고 이후 기록은 파일 끝에 추가.
        private func append(line: String) {
            guard let fileURL, let data = (line + "\n").data(using: .utf8) else { return }
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: fileURL)
            }
        }
    }
}
