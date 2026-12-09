from pathlib import Path
from subprocess import run
from tempfile import TemporaryDirectory

def src(path):
    return Path(path).read_text()

model = src("App/Composition/PanelGeometry.swift").split("struct ChipLabelSizing", 1)[0]
view = "final class WindowLabelWidthSliderView" + src("App/Scenes/WindowLabelWidthSlider.swift").split("final class WindowLabelWidthSliderView", 1)[1]
panel = "class NonConstrainingPanel" + src("App/Entry/NonConstrainingPanel.swift").split("class NonConstrainingPanel", 1)[1]
suite = src("Tests/Unit/ManualPanelHostTests.swift")
candidate = r'''
    private final class TrackingCell: NSSliderCell {
        var dragPoints: [CGPoint] = []

        // 이벤트 대기 대신 지정한 좌표를 AppKit의 실제 슬라이더 추적 메서드로 전달.
        override func trackMouse(
            with event: NSEvent, in rect: NSRect, of controlView: NSView, untilMouseUp flag: Bool
        ) -> Bool {
            guard let slider = controlView as? NSSlider else { return false }
            var previous = slider.convert(event.locationInWindow, from: nil)
            guard super.startTracking(at: previous, in: slider) else { return false }
            defer { super.stopTracking(last: previous, current: previous, in: slider, mouseIsUp: true) }
            slider.sendAction(slider.action, to: slider.target)
            for point in dragPoints {
                guard super.continueTracking(last: previous, current: point, in: slider) else { return false }
                slider.sendAction(slider.action, to: slider.target)
                previous = point
            }
            return true
        }
    }

    func testSliderMouseDownBracketsDragChangesButNotTrackClick() {
        let panel = makePanel(size: NSSize(width: 320, height: 50))
        panel.alphaValue = 0
        let slider = WindowLabelWidthSliderView()
        let cell = TrackingCell()
        cell.minValue = slider.minValue
        cell.maxValue = slider.maxValue
        cell.doubleValue = slider.doubleValue
        cell.target = slider.target
        cell.action = slider.action
        cell.isContinuous = slider.isContinuous
        slider.cell = cell
        slider.frame = NSRect(x: 10, y: 10, width: 300, height: 26)
        panel.contentView?.addSubview(slider)
        panel.orderFront(nil)
        slider.display()
        defer {
            panel.orderOut(nil)
            panel.close()
        }

        var began = 0
        var ended: [UInt64?] = []
        var updates: [(WindowLabelWidth, UInt64?)] = []
        slider.beginEditing = {
            began += 1
            return UInt64(began)
        }
        slider.endEditing = { ended.append($0) }
        slider.change = { updates.append(($0, $1)) }
        func mouseDown(at point: CGPoint) {
            let event = NSEvent.mouseEvent(
                with: .leftMouseDown,
                location: slider.convert(point, to: nil),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: 1
            )!
            slider.mouseDown(with: event)
        }

        let knob = cell.knobRect(flipped: slider.isFlipped)
        XCTAssertGreaterThan(knob.width, 0)
        let start = CGPoint(x: knob.midX, y: knob.midY)
        XCTAssertTrue(slider.bounds.contains(start), "bounds=\(slider.bounds), knob=\(knob)")
        let initialValue = slider.doubleValue
        cell.dragPoints = [CGPoint(x: start.x + 25, y: start.y), CGPoint(x: start.x + 50, y: start.y)]
        mouseDown(at: start)
        XCTAssertEqual(began, 1)
        XCTAssertEqual(ended, [1])
        XCTAssertFalse(updates.isEmpty)
        XCTAssertTrue(updates.allSatisfy { $0.1 == 1 })
        XCTAssertGreaterThan(slider.doubleValue, initialValue)

        updates = []
        cell.dragPoints = []
        mouseDown(at: CGPoint(x: 30, y: start.y))
        XCTAssertEqual(began, 1)
        XCTAssertEqual(ended, [1])
        XCTAssertFalse(updates.isEmpty)
        XCTAssertTrue(updates.allSatisfy { $0.1 == nil })
        XCTAssertLessThan(slider.doubleValue, initialValue)
    }
'''
candidate = candidate.replace('slider.change = { updates.append(($0, $1)) }',
                              'slider.change = { updates.append(($0, $1)); print("change", $0.points, $1 as Any) }')
make_panel = suite.split("    private func makePanel(", 1)[1].rsplit("}",1)[0]
support = '''import AppKit
var failureCount = 0
func check(_ success: Bool, _ message: String) { if !success { failureCount += 1; print("ASSERT FAILED", message) } }
func XCTFail(_ message: String) { check(false,message) }
func XCTAssertEqual<T: Equatable>(_ lhs: T, _ rhs: T) { check(lhs == rhs,"eq \\(lhs) \\(rhs)") }
func XCTAssertTrue(_ ok: Bool, _ message: String = "expected true") { check(ok,message) }
func XCTAssertFalse(_ ok: Bool) { check(!ok,"expected false") }
func XCTAssertGreaterThan<T: Comparable>(_ lhs: T, _ rhs: T) { check(lhs > rhs,"gt \\(lhs) \\(rhs)") }
func XCTAssertLessThan<T: Comparable>(_ lhs: T, _ rhs: T) { check(lhs < rhs,"lt \\(lhs) \\(rhs)") }
'''
main = support + model + view + panel + "\n@MainActor final class Suite {\n" + candidate + "\nfunc makePanel(" + make_panel + "}\nMainActor.assumeIsolated { _ = NSApplication.shared; Suite().testSliderMouseDownBracketsDragChangesButNotTrackClick() }; print(\"ASSERT FAILURES\",failureCount); exit(failureCount == 0 ? 0 : 1)"
with TemporaryDirectory(prefix="taskbar-ci-slider-") as directory:
    swift = Path(directory) / "main.swift"
    binary = swift.with_suffix("")
    swift.write_text(main)
    run(["xcrun", "swiftc", "-swift-version", "5", str(swift), "-o", str(binary)], check=True)
    for attempt in range(3):
        run([str(binary)], timeout=12, check=True)
