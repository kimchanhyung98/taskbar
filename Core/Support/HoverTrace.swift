import CoreGraphics
import Foundation
import QuartzCore

/// 任务条交互的手感诊断。默认关闭，`DOCK_HOVER_TRACE=1` 打开。
/// （文件名沿用 `hover-trace.jsonl`：它最初只量悬停，2026-08-17 扩到点击 / 最小化那条路径，
/// 2026-08-18 再扩到拖拽。所有手感诊断共用这一个开关和一个文件——多开一套 I/O 没有意义。）
///
/// 悬停部分回答两个问题：
/// 1. **鼠标匀速划过一排图标时，每个 chip 都收到悬停回调了吗？** 少了就是事件被合并掉了，
///    问题在主线程占用，不在气泡本身。
/// 2. **收到之后，把气泡摆到位花了多久？** 长就是渲染/窗口调用慢，那才是气泡自己的问题。
///
/// 顺带记主线程的**卡顿**：一个 8ms 的重复计时器，量每次实际触发比预定晚了多少。
/// 这是「事件被合并」的直接证据——AGENTS《Menus, Panels, And Screens》里那条 100ms 粘滞
/// 当年就是靠"主线程闲着但事件到得晚"才辨出来的，光看 CPU 占用看不出来。
///
/// 落盘在 `~/Library/Logs/io.github.kimchanhyung98.taskbar/hover-trace.jsonl`。
enum HoverTrace {
    static let isEnabled = DebugSwitch.hoverTrace.isEnabled(in: ProcessInfo.processInfo.environment)
    /// 宽度探针（`width` / `relayout` / `action`）单独可开：`DOCK_LABEL_PROBE=1` 不带 hover trace 的
    /// 8ms 卡顿采样和指针轮询——那两样会让主循环一直醒着，量动画时本身就是干扰。
    static let widthProbesEnabled =
        isEnabled || DebugSwitch.labelProbe.isEnabled(in: ProcessInfo.processInfo.environment)

    static func barArrowCursor(surface: String, decision: String) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"barArrowCursor\",\"surface\":\(quote(surface)),"
                + "\"decision\":\(quote(decision))}"
        )
    }

    /// chip 报告悬停进入 / 离开。
    static func hover(chipID: String, entered: Bool) {
        guard isEnabled else { return }
        Writer.shared.append("{\"t\":\(stamp()),\"kind\":\"hover\",\"chip\":\(quote(chipID)),\"in\":\(entered)}")
    }

    /// 协调器真正把气泡摆好用了多久（含 SwiftUI 重排 + setFrame）。
    static func present(chipID: String, cold: Bool, elapsed: CFTimeInterval) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"present\",\"chip\":\(quote(chipID)),"
                + "\"cold\":\(cold),\"ms\":\(round(elapsed * 10000) / 10)}"
        )
    }

    /// 主线程卡顿：预定 8ms 触发，实际晚了 `lateMs`。只记超过 12ms 的，免得自己刷屏。
    /// 60Hz 下一帧 16.7ms，所以 >16.7 基本等于至少掉一帧。
    static func mainLoopStall(lateMs: Double) {
        guard isEnabled, lateMs >= 12 else { return }
        Writer.shared.append("{\"t\":\(stamp()),\"kind\":\"stall\",\"lateMs\":\(round(lateMs * 10) / 10)}")
    }

    // MARK: - 点击 / 最小化那条路径（owner 2026-08-17 报「点击和最小化之后的动作会卡」）

    /// 任务条 body 求值一次。**用来回答「一次点击让整条重算了几次」**——
    /// `DockStripView` 订阅的是整个 `AppRuntime`，任何一个 `@Published` 变化都会打翻整条。
    static func stripBody(items: Int, surface: String) {
        guard isEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"stripBody\",\"items\":\(items),\"surface\":\(quote(surface))}"
        )
    }

    /// One geometry / hover input of the strip arrived (`onPreferenceChange`, `ScreenRectReader`, the
    /// hovered-entry write). `changed` separates "the callback fired" from "the value really moved".
    /// Read next to `stripBody`: it is the only way to tell which input a body evaluation followed —
    /// but several inputs can fold into one refresh, so the pairing is a correlation, not a cause.
    static func stripInput(_ name: String, surface: String, changed: @autoclosure () -> Bool) {
        guard isEnabled else { return }  // the comparison behind `changed` runs only when tracing
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"stripInput\",\"name\":\(quote(name)),"
                + "\"surface\":\(quote(surface)),\"changed\":\(changed())}"
        )
    }

    /// How long one named stretch of main-thread work took (`defer`-friendly: pass the start time,
    /// taken with `HoverTrace.now()` so the clock is not read when tracing is off).
    /// Only recorded above 1ms so a quiet path never floods the file.
    static func now() -> CFTimeInterval { isEnabled ? CACurrentMediaTime() : 0 }
    static func span(_ name: String, since start: CFTimeInterval) {
        guard isEnabled else { return }
        let ms = (CACurrentMediaTime() - start) * 1000
        guard ms >= 1 else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"span\",\"name\":\(quote(name)),\"ms\":\(round(ms * 10) / 10)}"
        )
    }

    /// 逐帧宽度探针（只在 trace 开着时有输出）：`who` = "panel"（AppKit 窗口 frame 的实时宽）或
    /// "content"（SwiftUI 条内容的实时布局宽）。两条曲线对着看，就知道内容与底板是不是同曲线同步走。
    static func width(_ who: String, _ width: CGFloat) {
        guard widthProbesEnabled else { return }
        Writer.shared.append(
            "{\"t\":\(stamp()),\"kind\":\"width\",\"who\":\(quote(who)),\"w\":\(round(width * 10) / 10)}"
        )
    }

    /// 用户动作的时间窗标记。没有它，日志里一堆卡顿不知道该算在谁头上。
    static func action(_ kind: String, phase: String) {
        guard widthProbesEnabled else { return }
        Writer.shared.append("{\"t\":\(stamp()),\"kind\":\"action\",\"what\":\(quote(kind)),\"phase\":\(quote(phase))}")
    }

    /// 顺序层真正落子后的可见序（只在拖拽诊断打开时记）。判「缝到底开在哪一格」的最终依据。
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
