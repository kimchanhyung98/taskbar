import AppKit
import Combine
import SwiftUI
import XCTest

@MainActor
final class ManualPanelHostTests: XCTestCase {
    func testNativeSliderMouseTrackingBracketsDragButNotTrackClick() {
        let panel = makePanel(size: NSSize(width: 320, height: 50))
        panel.alphaValue = 0
        let slider = WindowLabelWidthSliderView()
        slider.frame = NSRect(x: 10, y: 10, width: 300, height: 26)
        panel.contentView?.addSubview(slider)
        panel.orderFront(nil)
        panel.displayIfNeeded()
        defer {
            // 슬라이더가 소비하지 않은 합성 입력을 다음 AppKit 테스트에 남기지 않음.
            while NSApp.nextEvent(
                matching: [.leftMouseDragged, .leftMouseUp],
                until: .distantPast,
                inMode: .eventTracking,
                dequeue: true
            ) != nil {}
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
        let cell = slider.cell as! NSSliderCell
        let knob = cell.knobRect(flipped: slider.isFlipped)
        XCTAssertGreaterThan(knob.width, 0)
        let start = slider.convert(CGPoint(x: knob.midX, y: knob.midY), to: nil)
        let finish = CGPoint(x: start.x + 50, y: start.y)
        func event(_ type: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 0,
                clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            )!
        }
        func gesture(from start: CGPoint, dragThrough points: [CGPoint], to end: CGPoint) {
            var dragPoints = points
            // 마우스를 누른 뒤 추적 루프에서 드래그와 버튼 해제를 실제 입력 순서로 전달.
            let timer = Timer(timeInterval: 0.02, repeats: true) { timer in
                MainActor.assumeIsolated {
                    if dragPoints.isEmpty {
                        NSApp.postEvent(event(.leftMouseUp, end), atStart: true)
                        timer.invalidate()
                    } else {
                        NSApp.postEvent(event(.leftMouseDragged, dragPoints.removeFirst()), atStart: true)
                    }
                }
            }
            RunLoop.main.add(timer, forMode: .eventTracking)
            defer { timer.invalidate() }
            NSApp.postEvent(event(.leftMouseDown, start), atStart: true)
            guard
                let down = NSApp.nextEvent(
                    matching: .leftMouseDown,
                    until: .distantPast,
                    inMode: .default,
                    dequeue: true
                )
            else {
                return XCTFail("슬라이더를 누른 이벤트를 큐에서 가져와야 한다.")
            }
            slider.mouseDown(with: down)
        }
        let initialValue = slider.doubleValue
        gesture(from: start, dragThrough: [CGPoint(x: start.x + 25, y: start.y), finish], to: finish)
        XCTAssertEqual(began, 1)
        XCTAssertEqual(ended, [1])
        XCTAssertFalse(updates.isEmpty)
        XCTAssertTrue(updates.allSatisfy { $0.1 == 1 })
        XCTAssertGreaterThan(slider.doubleValue, initialValue)

        updates = []
        let track = slider.convert(CGPoint(x: 30, y: knob.midY), to: nil)
        gesture(from: track, dragThrough: [], to: track)
        XCTAssertEqual(began, 1)
        XCTAssertEqual(ended, [1])
        XCTAssertFalse(updates.isEmpty)
        XCTAssertTrue(updates.allSatisfy { $0.1 == nil })
        XCTAssertLessThan(slider.doubleValue, initialValue)
    }

    func testLayoutSessionsAreExclusiveAndOldTokensCannotEndTheirSuccessor() {
        let session = TaskbarLayoutSession()
        var events: [String] = []
        session.prepare = { events.append("begin:\($0)") }
        session.commit = { events.append("commit") }
        session.release = { events.append("release:\($0)") }
        let width = session.begin(.labelWidth)
        let height = session.begin(.height)
        XCTAssertGreaterThan(height, width)
        XCTAssertFalse(session.accepts(width, kind: .labelWidth))
        XCTAssertTrue(session.accepts(height, kind: .height))
        XCTAssertEqual(events, ["begin:labelWidth", "commit", "release:labelWidth", "begin:height"])
        session.end(token: width)
        XCTAssertTrue(session.accepts(height, kind: .height))
        session.end(token: height)
        session.end(token: height)
        XCTAssertEqual(Array(events.suffix(2)), ["commit", "release:height"])
        XCTAssertEqual(events.count, 6)
        XCTAssertNil(session.active)
    }

    func testAllDisplayModesAndUnplugReleaseOnlyTheSelectedWakeInhibitorAfterFinalCommit() {
        let screens = [
            CGRect(x: 0, y: 0, width: 1000, height: 800),
            CGRect(x: 1000, y: 0, width: 1000, height: 800),
        ]
        let modes: [TaskbarScreenPlacement] = [
            .followMouse, .mainDisplay, .pinned(.init(uuid: "B", name: "B")),
            .allScreens,
        ]
        for mode in modes {
            let keys = TaskbarDisplaySet.desiredUnitKeys(
                placement: mode,
                connectedKeys: ["A", "B"],
                physicalDisplayCount: 2
            )
            let frames: [CGRect?] = keys.map { $0 == "B" ? screens[1] : screens[0] }
            let wake = TaskbarLayoutSession.wakeUnitIndex(
                screenFrames: frames,
                settingsScreen: screens[1],
                pointer: CGPoint(x: 10, y: 10)
            )!
            XCTAssertEqual(wake, keys.count == 1 ? 0 : 1)
            XCTAssertEqual(
                TaskbarLayoutSession.wakeUnitIndex(
                    screenFrames: frames,
                    settingsScreen: nil,
                    pointer: CGPoint(x: 10, y: 10)
                ),
                0
            )
            var visibility = keys.map { _ in PanelVisibilityState() }
            var finalCommit = false
            let session = TaskbarLayoutSession()
            session.prepare = { _ in visibility[wake].setInhibitor(.interactiveLabelWidth, active: true) }
            session.commit = {
                XCTAssertTrue(visibility[wake].autoHideInhibitors.contains(.interactiveLabelWidth))
                finalCommit = true
            }
            session.release = { _ in
                XCTAssertTrue(finalCommit)
                visibility[wake].setInhibitor(.interactiveLabelWidth, active: false)
            }
            for nextMode in modes {
                let token = session.begin(.labelWidth)
                XCTAssertEqual(visibility.filter { !$0.autoHideInhibitors.isEmpty }.count, 1)
                // 화면별 모드의 패널 키가 같아도 재구성 시 진행 중인 배치 세션 종료.
                session.end()
                _ = TaskbarDisplaySet.desiredUnitKeys(
                    placement: nextMode,
                    connectedKeys: ["A", "B"],
                    physicalDisplayCount: 2
                )
                XCTAssertTrue(visibility.allSatisfy { $0.autoHideInhibitors.isEmpty })
                XCTAssertFalse(session.accepts(token, kind: .labelWidth))
            }
            session.begin(.labelWidth)
            session.end()
            let unplugged = TaskbarDisplaySet.desiredUnitKeys(
                placement: mode,
                connectedKeys: ["A"],
                physicalDisplayCount: 1
            )
            XCTAssertEqual(unplugged.count, 1)
            XCTAssertTrue(visibility.allSatisfy { $0.autoHideInhibitors.isEmpty })
            XCTAssertNil(session.active)
        }
        XCTAssertNil(TaskbarLayoutSession.wakeUnitIndex(screenFrames: [], settingsScreen: nil, pointer: .zero))
    }

    private struct SizedProbeView: View {
        let size: CGSize

        var body: some View {
            Color.clear.frame(width: size.width, height: size.height)
        }
    }

    private final class FittingProbeView: NSView {
        var desiredSize = NSSize(width: 240, height: 80)

        override var fittingSize: NSSize { desiredSize }
        override var intrinsicContentSize: NSSize { desiredSize }
    }

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
    }

    func testHostedViewIsIsolatedFromPanelContentView() {
        let panel = makePanel()
        let content = NSView()

        let host = ManualPanelHost(contentView: content, in: panel)

        XCTAssertTrue(host.contentView === content)
        XCTAssertFalse(panel.contentView === content)
        XCTAssertEqual(panel.contentView?.subviews.count, 1)
        XCTAssertTrue(panel.contentView?.subviews.first === content)
    }

    func testTaskbarBackdropPaintsEveryCornerAtMaximumTransparency() throws {
        let backdrop = NSHostingView(rootView: TaskbarBackdrop(transparency: 100))
        backdrop.frame = CGRect(x: 0, y: 0, width: 90, height: 30)
        backdrop.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(backdrop.bitmapImageRepForCachingDisplay(in: backdrop.bounds))
        backdrop.cacheDisplay(in: backdrop.bounds, to: bitmap)
        let center = try XCTUnwrap(bitmap.colorAt(x: bitmap.pixelsWide / 2, y: bitmap.pixelsHigh / 2))
        XCTAssertGreaterThan(center.alphaComponent, 0)
        for x in [0, bitmap.pixelsWide - 1] {
            for y in [0, bitmap.pixelsHigh - 1] {
                let corner = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
                XCTAssertEqual(corner.alphaComponent, center.alphaComponent, accuracy: 1.0 / 255)
            }
        }
    }

    func testTaskbarBackdropReceivesClicksAtBothBottomCorners() throws {
        guard let screen = NSScreen.main else { throw XCTSkip("화면이 있어야 창의 클릭 대상을 확인할 수 있다.") }
        let session = CGSessionCopyCurrentDictionary() as? [String: Any]
        let displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        try XCTSkipIf(
            session?["CGSSessionScreenIsLocked"] as? Bool == true
                || session?[kCGSessionOnConsoleKey as String] as? Bool == false
                || displayID.map { CGDisplayIsAsleep($0.uint32Value) != 0 } == true,
            "잠금이 풀려 있고 디스플레이가 켜져 있어야 WindowServer의 클릭 대상을 확인할 수 있다."
        )
        let panel = makePanel(size: NSSize(width: 90, height: 30))
        let reference = makePanel(size: panel.frame.size)
        for window in [panel, reference] {
            window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
            window.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX, y: screen.visibleFrame.midY))
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
        }
        defer {
            reference.close()
            panel.close()
        }
        let backdrop = NSHostingView(rootView: TaskbarBackdrop(transparency: 100))
        _ = ManualPanelHost(contentView: backdrop, in: panel)
        panel.orderFront(nil)
        reference.ignoresMouseEvents = true
        reference.order(.above, relativeTo: panel.windowNumber)
        panel.displayIfNeeded()

        // 기준 창 위에 있는 다른 앱 창은 클릭 대상 조회에서 제외.
        let frame = panel.frame
        let deadline = Date(timeIntervalSinceNow: 1)
        repeat {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            let hitsBothCorners = [frame.minX + 1, frame.maxX - 1].allSatisfy { x in
                let point = NSPoint(x: x, y: frame.minY + 1)
                return NSWindow.windowNumber(at: point, belowWindowWithWindowNumber: reference.windowNumber)
                    == panel.windowNumber
            }
            if hitsBothCorners { return }
        } while Date() < deadline
        XCTFail("작업 표시줄 아래쪽 양쪽 모서리에서 패널이 클릭을 받아야 한다.")
    }

    func testHostedViewTracksPanelContentBounds() {
        let panel = makePanel(size: NSSize(width: 320, height: 100))
        let content = NSView()
        _ = ManualPanelHost(contentView: content, in: panel)

        XCTAssertEqual(content.frame, panel.contentView?.bounds)

        panel.setContentSize(NSSize(width: 640, height: 180))

        XCTAssertEqual(content.frame, panel.contentView?.bounds)
        XCTAssertEqual(content.frame.size, NSSize(width: 640, height: 180))
    }

    func testFittingSizeIsDelegatedToHostedView() {
        let panel = makePanel()
        let content = FittingProbeView()
        let host = ManualPanelHost(contentView: content, in: panel)

        XCTAssertEqual(host.fittingSize, NSSize(width: 240, height: 80))

        content.desiredSize = NSSize(width: 420, height: 160)

        XCTAssertEqual(host.fittingSize, NSSize(width: 420, height: 160))
    }

    func testHostedDesiredSizeChangeDoesNotResizePanel() {
        let panel = makePanel(size: NSSize(width: 500, height: 120))
        let content = FittingProbeView()
        _ = ManualPanelHost(contentView: content, in: panel)
        let originalFrame = panel.frame

        content.desiredSize = NSSize(width: 900, height: 400)
        content.invalidateIntrinsicContentSize()
        content.needsLayout = true
        panel.layoutIfNeeded()

        XCTAssertEqual(panel.frame, originalFrame)
    }

    func testHostingViewSizeChangeDoesNotResizeVisiblePanel() {
        let panel = makePanel(size: NSSize(width: 500, height: 120))
        panel.alphaValue = 0
        let content = NSHostingView(rootView: SizedProbeView(size: CGSize(width: 240, height: 80)))
        _ = ManualPanelHost(contentView: content, in: panel)
        panel.orderFront(nil)
        defer {
            panel.orderOut(nil)
            panel.close()
        }
        panel.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        let originalFrame = panel.frame

        content.rootView = SizedProbeView(size: CGSize(width: 900, height: 400))
        content.invalidateIntrinsicContentSize()
        content.needsLayout = true
        panel.layoutIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.02))

        XCTAssertEqual(panel.frame, originalFrame)
    }

    func testZeroSizedPanelStillMeasuresHostingContent() {
        let panel = makePanel(size: .zero)
        let content = NSHostingView(rootView: SizedProbeView(size: CGSize(width: 380, height: 36)))
        let host = ManualPanelHost(contentView: content, in: panel)

        panel.layoutIfNeeded()

        XCTAssertEqual(host.fittingSize, NSSize(width: 380, height: 36))
        XCTAssertEqual(panel.frame.size, .zero)
    }

    func testReplacingPanelContentDetachesHostedViewFromWindow() {
        let panel = makePanel()
        let content = NSView()
        let host = ManualPanelHost(contentView: content, in: panel)
        XCTAssertTrue(content.window === panel)

        panel.contentView = NSView()

        XCTAssertNil(content.window)
        XCTAssertFalse(panel.contentView === content)
        XCTAssertTrue(host.contentView === content)
    }

    private func makePanel(size: NSSize = NSSize(width: 400, height: 100)) -> NonConstrainingPanel {
        NonConstrainingPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
    }
}
