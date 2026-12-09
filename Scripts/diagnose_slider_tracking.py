from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

def src(path):
    return Path(path).read_text()

model = src("App/Composition/PanelGeometry.swift").split("struct ChipLabelSizing", 1)[0]
view = "final class WindowLabelWidthSliderView" + src("App/Scenes/WindowLabelWidthSlider.swift").split("final class WindowLabelWidthSliderView", 1)[1]
panel = "class NonConstrainingPanel" + src("App/Entry/NonConstrainingPanel.swift").split("class NonConstrainingPanel", 1)[1]
suite = src("Tests/Unit/ManualPanelHostTests.swift")
method = suite.split("func testNativeSliderMouseTrackingBracketsDragButNotTrackClick() {", 1)[1].split("    func testLayoutSessions", 1)[0].rsplit("}", 1)[0]
make_panel = suite.split("    private func makePanel(", 1)[1].rsplit("}", 1)[0]
method = method.replace("        let knob = cell.knobRect", """
        func geometry(_ label: String) {
            print(label, "slider",slider.frame,slider.bounds,"track",cell.trackRect,
                "knob",cell.knobRect(flipped: slider.isFlipped),"flipped",slider.isFlipped,
                "window",panel.windowNumber,"visible",panel.isVisible,"appActive",NSApp.isActive)
        }
        geometry("initial")
        if mode != "baseline" {
            slider.display()
        }
        geometry("sized")
        let knob = cell.knobRect""")
method = method.replace("NSApp.postEvent(event(.leftMouseDown, start), atStart: true)", """let originalDown = event(.leftMouseDown, start)
            geometry("before-post")
            NSApp.postEvent(originalDown, atStart: true)""")
method = method.replace("slider.mouseDown(with: down)", """geometry("after-dequeue")
            let selected = mode == "original" ? originalDown : down
            for (label, e) in [("original",originalDown), ("dequeued",down)] {
                let point = slider.convert(e.locationInWindow, from: nil)
                print(label,"window",e.windowNumber,"expected",panel.windowNumber,"point",
                      e.locationInWindow,"requested",start,"local",point,"knobHit",
                      cell.knobRect(flipped:slider.isFlipped).contains(point))
            }
            print("identity", originalDown === down, "current", NSApp.currentEvent?.type.rawValue as Any)
            if mode.contains("prequeue") || mode.contains("drag-ahead") {
                var sequence = points.map { event(.leftMouseDragged, $0) }
                if mode.contains("prequeue") {
                    sequence.append(event(.leftMouseUp, end))
                    timer.invalidate()
                }
                for e in sequence.reversed() { NSApp.postEvent(e, atStart: true) }
                dragPoints = []
                print("prequeued", sequence.map { $0.type.rawValue }, sequence.map { $0.timestamp })
            }
            if mode.hasSuffix("-app") {
                NSApp.sendEvent(selected)
            } else if mode.hasSuffix("-window") {
                panel.sendEvent(selected)
            } else {
                slider.mouseDown(with: selected)
            }
            print("after-tracking",slider.doubleValue,"remainingDrags",dragPoints.count)
            geometry("after-tracking")""")
method = method.replace("if dragPoints.isEmpty {", """print("timer", dragPoints)
                    if dragPoints.isEmpty {""")
method = method.replace("slider.change = { updates.append(($0, $1)) }","slider.change = { updates.append(($0, $1)); print(\"changed\",$0.points,$1 as Any) }")
support = '''import AppKit
var failureCount = 0
func check(_ success: Bool, _ message: String) { if !success { failureCount += 1; print("ASSERT FAILED", message) } }
func XCTFail(_ message: String) { check(false,message) }
func XCTAssertEqual<T: Equatable>(_ lhs: T, _ rhs: T) { check(lhs == rhs,"eq \\(lhs) \\(rhs)") }
func XCTAssertTrue(_ ok: Bool) { check(ok,"expected true") }
func XCTAssertFalse(_ ok: Bool) { check(!ok,"expected false") }
func XCTAssertGreaterThan<T: Comparable>(_ lhs: T, _ rhs: T) { check(lhs > rhs,"gt \\(lhs) \\(rhs)") }
func XCTAssertLessThan<T: Comparable>(_ lhs: T, _ rhs: T) { check(lhs < rhs,"lt \\(lhs) \\(rhs)") }
'''
main = support + model + view + panel + "\n@MainActor func makePanel(" + make_panel + "\n@MainActor func runGesture(_ mode: String) {" + method + "}\nMainActor.assumeIsolated { _ = NSApplication.shared; runGesture(CommandLine.arguments[1]) }; print(\"ASSERT FAILURES\",failureCount)"
with TemporaryDirectory(prefix="taskbar-ci-slider-") as directory:
    swift = Path(directory) / "main.swift"
    binary = swift.with_suffix("")
    swift.write_text(main)
    run(["xcrun", "swiftc", "-swift-version", "5", str(swift), "-o", str(binary)], check=True)
    for mode in ["baseline", "display", "display-app", "display-window", "prequeue", "prequeue-app", "prequeue-window",
                 "drag-ahead", "drag-ahead-app", "drag-ahead-window"]:
        print("====", mode, flush=True)
        run([str(binary),mode], timeout=12, check=True)
