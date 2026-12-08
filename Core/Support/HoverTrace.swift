import CoreGraphics
import Foundation
import QuartzCore

/// 호버·창 동작·레이아웃의 시간을 사용자가 켠 경우에만 로컬 JSONL로 기록.
enum HoverTrace {
    static let isEnabled = DebugSwitch.hoverTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    /// 레이블 폭만 측정할 때는 메인 루프 지연 샘플러를 실행할 필요가 없음.
    static let widthProbesEnabled =
        isEnabled || DebugSwitch.labelProbe.isEnabled(in: ProcessInfo.processInfo.environment)

    /// 화살표 커서 사용 여부와 판정 영역을 기록.
    static func barArrowCursor(surface: String, decision: String) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"barArrowCursor\",\"surface\":\(quote(surface)),"
                + "\"decision\":\(quote(decision))}"
        )
    }

    /// 창 항목별 포인터 진입·이탈 시점 기록.
    static func hover(chipID: String, entered: Bool) {
        guard isEnabled else { return }
        Writer.shared.append("{\"t\":\(stamp()),\"kind\":\"hover\",\"chip\":\(quote(chipID)),\"in\":\(entered)}")
    }

    /// 미리 준비된 패널과 처음 만든 패널을 구분해 표시 소요 시간 측정.
    static func present(chipID: String, cold: Bool, elapsed: CFTimeInterval) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"present\",\"chip\":\(quote(chipID)),"
                + "\"cold\":\(cold),\"ms\":\(round(elapsed * 10000) / 10)}"
        )
    }

    /// 메인 루프 지연이 12ms 이상인 경우만 기록.
    static func mainLoopStall(lateMs: Double) {
        guard isEnabled, lateMs >= 12 else { return }
        Writer.shared.append("{\"t\":\(stamp()),\"kind\":\"stall\",\"lateMs\":\(round(lateMs * 10) / 10)}")
    }

    /// 작업표시줄을 다시 그릴 때 항목 수와 표시 영역 기록.
    static func stripBody(items: Int, surface: String) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"stripBody\",\"items\":\(items),\"surface\":\(quote(surface))}"
        )
    }

    /// 추적을 켰을 때만 입력값 변경 비교를 수행.
    static func stripInput(_ name: String, surface: String, changed: @autoclosure () -> Bool) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"stripInput\",\"name\":\(quote(name)),"
                + "\"surface\":\(quote(surface)),\"changed\":\(changed())}"
        )
    }

    static func now() -> CFTimeInterval { isEnabled ? CACurrentMediaTime() : 0 }

    /// 1ms 미만 구간은 제외하고 작업 소요 시간을 0.1ms 단위로 기록.
    static func span(_ name: String, since start: CFTimeInterval) {
        guard isEnabled else { return }
        let ms = (CACurrentMediaTime() - start) * 1000
        guard ms >= 1 else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"span\",\"name\":\(quote(name)),\"ms\":\(round(ms * 10) / 10)}"
        )
    }

    /// 폭 측정만 활성화한 경우에도 레이아웃 폭 기록.
    static func width(_ who: String, _ width: CGFloat) {
        guard widthProbesEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"width\",\"who\":\(quote(who)),\"w\":\(round(width * 10) / 10)}"
        )
    }

    static func action(_ kind: String, phase: String) {
        guard widthProbesEnabled else { return }
        Writer.shared.append("{\"t\":\(stamp()),\"kind\":\"action\",\"what\":\(quote(kind)),\"phase\":\(quote(phase))}")
    }

    /// 항목 순서가 바뀌는 시점을 대조할 수 있도록 같은 순서로 ID 저장.
    static func liveOrder(_ ids: [String]) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"liveOrder\",\"ids\":[\(ids.map(quote).joined(separator: ","))]}"
        )
    }

    private static func stamp() -> Double { round(CACurrentMediaTime() * 10000) / 10 }

    private static func quote(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\\\""))\""
    }

    private final class Writer {
        static let shared = Writer()
        private let queue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).hovertrace")

        /// 메인 스레드를 막지 않도록 단일 큐에서 로그 파일에 순서대로 추가.
        func append(_ line: String) {
            queue.async { [self] in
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

        private lazy var fileURL: URL? = {
            let fm = FileManager.default
            guard let base = fm.urls(for: .libraryDirectory, in: .userDomainMask).first else { return nil }
            let dir = base.appendingPathComponent("Logs/\(TaskbarIdentity.bundleID)", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir.appendingPathComponent("hover-trace.jsonl")
        }()
    }
}
