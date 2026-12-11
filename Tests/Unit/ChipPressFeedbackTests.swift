import AppKit
import CoreGraphics
import SwiftUI
import XCTest

/// 누르는 즉시 시작하는 피드백의 최소 유지 시간과 해제 조건 검증.
final class ChipPressFeedbackTests: XCTestCase {

    // MARK: - 버튼 눌림의 최소 표시 시간

    /// 아주 짧은 클릭도 눌림 배율 0.93이 보이도록 최소 90ms 유지.
    func testVeryFastClickIsHeldUpToTheMinimum() {
        let hold = ChipPressDecision.holdAfterRelease(pressedAt: 100.0, releasedAt: 100.005)
        XCTAssertEqual(hold, ChipPressDecision.minimumHold - 0.005, accuracy: 1e-9)
    }

    /// 최소 유지 시간이 지난 클릭은 마우스를 놓는 즉시 해제.
    func testSlowClickReleasesImmediately() {
        XCTAssertEqual(
            ChipPressDecision.holdAfterRelease(pressedAt: 100.0, releasedAt: 100.5),
            0
        )
    }

    func testExactlyAtMinimumReleasesImmediately() {
        XCTAssertEqual(
            ChipPressDecision.holdAfterRelease(
                pressedAt: 100.0,
                releasedAt: 100.0 + ChipPressDecision.minimumHold
            ),
            0
        )
    }

    func testMissingPressTimestampHoldsFullMinimum() {
        XCTAssertEqual(
            ChipPressDecision.holdAfterRelease(pressedAt: nil, releasedAt: 100.0),
            ChipPressDecision.minimumHold
        )
    }

    /// 마우스를 놓은 시각이 누른 시각보다 빨라도 음수 지연 없이 최소 시간 유지.
    func testReleaseBeforePressNeverReturnsNegative() {
        let hold = ChipPressDecision.holdAfterRelease(pressedAt: 100.0, releasedAt: 99.0)
        XCTAssertEqual(hold, ChipPressDecision.minimumHold)
        XCTAssertGreaterThanOrEqual(hold, 0)
    }

    // MARK: - 버튼 눌림 시간과 축소 비율

    /// 제스처 취소로 onEnded가 누락되어도 최대 유지 시간으로 강제 해제.
    /// 정상적인 길게 누르기를 방해하지 않도록 최소 유지 시간보다 충분히 길게 설정.
    func testWatchdogIsWellAboveMinimumHold() {
        XCTAssertGreaterThan(ChipPressDecision.maximumHold, ChipPressDecision.minimumHold * 5)
    }

    /// 눌림 상태의 배율 0.93 유지.
    func testPressedScaleMatchesPreviousLiteral() {
        XCTAssertEqual(ChipPressDecision.pressedScale, 0.93)
    }

    /// 최소 눌림 시간 90ms 유지.
    func testMinimumHoldMatchesPreviousTimer() {
        XCTAssertEqual(ChipPressDecision.minimumHold, 0.09, accuracy: 1e-9)
    }
}

@MainActor
final class ChipPressGestureTests: XCTestCase {
    private final class GestureState: ObservableObject {
        @Published var isPressed = false
        var activations = 0
        var dragStarts = 0
    }

    private struct GestureProbe: View {
        @ObservedObject var state: GestureState

        var body: some View {
            Rectangle().fill(Color.blue)
                .frame(width: 200, height: 60)
                .contentShape(Rectangle())
                .onTapGesture { state.activations += 1 }
                .chipPressGesture(isPressed: $state.isPressed) {
                    state.dragStarts += 1
                    return NSItemProvider(object: "chip" as NSString)
                }
        }
    }

    private struct NativeDragProbe: View {
        @ObservedObject var state: GestureState

        var body: some View {
            Rectangle().fill(Color.blue)
                .frame(width: 200, height: 60)
                .contentShape(Rectangle())
                .onTapGesture { state.activations += 1 }
                .onDrag {
                    state.dragStarts += 1
                    return NSItemProvider(object: "chip" as NSString)
                }
        }
    }

    private struct NativeDragWithoutTapProbe: View {
        @ObservedObject var state: GestureState

        var body: some View {
            Rectangle().fill(Color.blue)
                .frame(width: 200, height: 60)
                .contentShape(Rectangle())
                .onDrag {
                    state.dragStarts += 1
                    return NSItemProvider(object: "chip" as NSString)
                }
        }
    }

    private final class MouseEventProbe: NSView {
        var downs = 0
        var drags = 0
        var ups = 0

        override func mouseDown(with event: NSEvent) { downs += 1 }
        override func mouseDragged(with event: NSEvent) { drags += 1 }
        override func mouseUp(with event: NSEvent) { ups += 1 }
    }

    func testClickActivatesOnceWithoutStartingDrag() throws {
        let state = GestureState()
        let window = try makeWindow(content: GestureProbe(state: state))
        defer { window.close() }
        let point = NSPoint(x: 150, y: 50)

        try send(mouseEvent(.leftMouseDown, at: point, in: window))
        XCTAssertTrue(state.isPressed)
        XCTAssertEqual(state.activations, 0)
        try send(mouseEvent(.leftMouseUp, at: point, in: window))

        XCTAssertEqual(state.activations, 1)
        XCTAssertEqual(state.dragStarts, 0)
        assertPressReleased(state)
    }

    func testDragStartsWithoutActivatingAndReleasesPress() throws {
        let state = GestureState()
        let window = try makeWindow(content: GestureProbe(state: state))
        defer { window.close() }
        try assertDrag(state: state, in: window, expectsPress: true)
    }

    func testNativeDragStartsWithoutActivating() throws {
        let state = GestureState()
        let window = try makeWindow(content: NativeDragProbe(state: state))
        defer { window.close() }
        try assertDrag(state: state, in: window, expectsPress: false)
    }

    func testYNativeDragWithoutTapGesture() throws {
        // 탭 제스처의 영향을 비교하는 임시 진단이며 원인 확인 후 제거합니다.
        let state = GestureState()
        let window = try makeWindow(content: NativeDragWithoutTapProbe(state: state))
        defer { window.close() }
        defer {
            print(
                "[DEBUG-chip-drag-env] case=without-tap dragStarts=\(state.dragStarts) activations=\(state.activations)"
            )
        }
        try assertDrag(state: state, in: window, expectsPress: false)
    }

    func testZNativeDragWithTwoMovements() throws {
        // 이동 이벤트 수의 영향을 비교하는 임시 진단이며 원인 확인 후 제거합니다.
        let state = GestureState()
        let window = try makeWindow(content: NativeDragProbe(state: state))
        defer { window.close() }
        defer {
            print(
                "[DEBUG-chip-drag-env] case=two-movements dragStarts=\(state.dragStarts) activations=\(state.activations)"
            )
        }
        try assertDrag(state: state, in: window, expectsPress: false, splitDrag: true)
    }

    func testZZAppKitReceivesDragEvents() throws {
        // SwiftUI를 거치지 않는 앱 큐와 NSView 사이의 입력 전달만 확인하는 임시 진단.
        let window = try makeWindow(content: EmptyView())
        defer { window.close() }
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 300, height: 100))
        let probe = MouseEventProbe(frame: NSRect(x: 50, y: 20, width: 200, height: 60))
        content.addSubview(probe)
        window.contentView = content
        window.displayIfNeeded()
        defer {
            print("[DEBUG-chip-drag-env] case=appkit downs=\(probe.downs) drags=\(probe.drags) ups=\(probe.ups)")
        }
        let start = NSPoint(x: 150, y: 50)
        let end = NSPoint(x: 190, y: 50)
        try send(mouseEvent(.leftMouseDown, at: start, in: window))
        try send(dragEvent(from: start, to: end, in: window))
        try send(mouseEvent(.leftMouseUp, at: end, in: window))
        XCTAssertEqual(probe.downs, 1)
        XCTAssertEqual(probe.drags, 1)
        XCTAssertEqual(probe.ups, 1)
    }

    private func assertDrag(
        state: GestureState,
        in window: NSWindow,
        expectsPress: Bool,
        splitDrag: Bool = false
    ) throws {
        let app = NSApplication.shared
        let start = NSPoint(x: 150, y: 50)
        let end = NSPoint(x: 190, y: 50)
        let firstEnd = splitDrag ? NSPoint(x: 170, y: 50) : end
        try send(mouseEvent(.leftMouseDown, at: start, in: window))
        if expectsPress { XCTAssertTrue(state.isPressed) }
        let drag = try dragEvent(from: start, to: firstEnd, in: window)
        var secondDrag: NSEvent?
        var releaseEvent: NSEvent?
        var releasePosted = false
        let postSecondDrag: @MainActor @Sendable () -> Void = {
            guard splitDrag, secondDrag == nil, !releasePosted else { return }
            do {
                let event = try self.dragEvent(from: firstEnd, to: end, in: window)
                XCTAssertLessThanOrEqual(drag.timestamp, event.timestamp)
                secondDrag = event
                app.postEvent(event, atStart: true)
            } catch {
                XCTFail("두 번째 드래그 이벤트 생성 실패: \(error)")
            }
        }
        var secondTimer: Timer?
        if splitDrag {
            let timer = Timer(timeInterval: 0.05, repeats: false) { _ in
                MainActor.assumeIsolated { postSecondDrag() }
            }
            RunLoop.main.add(timer, forMode: .default)
            RunLoop.main.add(timer, forMode: .eventTracking)
            secondTimer = timer
        }
        defer { secondTimer?.invalidate() }
        // 드래그를 처리할 시간을 준 뒤 네이티브 추적 루프에 마우스 업을 전달합니다.
        let release: @MainActor @Sendable () -> Void = {
            do {
                if splitDrag { postSecondDrag() }
                let up = try self.mouseEvent(.leftMouseUp, at: end, in: window)
                XCTAssertLessThanOrEqual((secondDrag ?? drag).timestamp, up.timestamp)
                releaseEvent = up
                // 분할 입력은 아직 남은 두 번째 이동 뒤에 해제를 넣어 순서를 보존합니다.
                app.postEvent(up, atStart: !splitDrag)
                releasePosted = true
            } catch {
                XCTFail("마우스 업 이벤트 생성 실패: \(error)")
            }
        }
        let timer = Timer(timeInterval: 0.1, repeats: false) { _ in
            MainActor.assumeIsolated { release() }
        }
        RunLoop.main.add(timer, forMode: .default)
        RunLoop.main.add(timer, forMode: .eventTracking)
        defer { timer.invalidate() }
        func sendPendingSecondDrag() throws {
            guard let secondDrag,
                let pending = app.nextEvent(
                    matching: .leftMouseDragged,
                    until: .distantPast,
                    inMode: .default,
                    dequeue: false
                ), pending === secondDrag
            else { return }
            _ = app.nextEvent(matching: .leftMouseDragged, until: .distantPast, inMode: .default, dequeue: true)
            if releasePosted {
                let pendingUp = app.nextEvent(
                    matching: .leftMouseUp,
                    until: .distantPast,
                    inMode: .default,
                    dequeue: false
                )
                guard pendingUp === releaseEvent else {
                    XCTFail("마우스 업이 소비된 뒤 남은 두 번째 드래그는 전달하지 않습니다.")
                    return
                }
            }
            try send(pending)
        }
        try send(drag)
        let releaseDeadline = Date(timeIntervalSinceNow: 1)
        while !releasePosted && Date() < releaseDeadline {
            try sendPendingSecondDrag()
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        try sendPendingSecondDrag()
        XCTAssertTrue(releasePosted, "드래그 입력은 예약한 마우스 업으로 끝나야 합니다.")
        if splitDrag { XCTAssertNotNil(secondDrag) }
        // 드래그가 시작하지 않은 실패 경로에서도 입력이 다음 테스트에 남지 않게 합니다.
        if let pending = app.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try send(pending)
        }

        XCTAssertEqual(state.dragStarts, 1)
        XCTAssertEqual(state.activations, 0)
        if expectsPress { assertPressReleased(state) }
    }

    private func dragEvent(from start: NSPoint, to end: NSPoint, in window: NSWindow) throws -> NSEvent {
        let original = try mouseEvent(.leftMouseDragged, at: end, in: window)
        XCTAssertTrue(original.window === window)
        XCTAssertEqual(original.windowNumber, window.windowNumber)
        let before = (
            type: original.type, windowNumber: original.windowNumber,
            window: original.window, location: original.locationInWindow
        )
        let cgEvent = try XCTUnwrap(original.cgEvent)
        // 합성 NSEvent의 기본 이동량은 0이므로 실제 좌표 차이를 전달합니다.
        cgEvent.setDoubleValueField(.mouseEventDeltaX, value: end.x - start.x)
        let drag = try XCTUnwrap(NSEvent(cgEvent: cgEvent))
        XCTAssertEqual(drag.type, before.type)
        XCTAssertEqual(drag.windowNumber, before.windowNumber)
        XCTAssertTrue(drag.window === before.window)
        XCTAssertEqual(drag.locationInWindow, before.location)
        XCTAssertEqual(drag.deltaX, end.x - start.x)
        print(
            "[DEBUG-chip-drag-event] type=\(before.type.rawValue)->\(drag.type.rawValue) "
                + "windowNumber=\(before.windowNumber)->\(drag.windowNumber) window=\(drag.window === before.window) "
                + "location=\(before.location)->\(drag.locationInWindow) deltaX=\(drag.deltaX)"
        )
        return drag
    }

    private func makeWindow<Content: View>(content: Content) throws -> NSWindow {
        _ = NSApplication.shared
        let screen = try XCTUnwrap(NSScreen.main)
        let window = NSWindow(
            contentRect: NSRect(
                x: screen.visibleFrame.minX + 20,
                y: screen.visibleFrame.minY + 20,
                width: 300,
                height: 100
            ),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0
        let host = NSHostingView(rootView: content)
        window.contentView = host
        window.orderBack(nil)
        host.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
        XCTAssertNotNil(window.screen)
        return window
    }

    private func mouseEvent(_ type: NSEvent.EventType, at point: NSPoint, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(
            NSEvent.mouseEvent(
                with: type,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: type == .leftMouseUp ? 0 : 1
            )
        )
    }

    private func send(_ event: NSEvent) throws {
        let app = NSApplication.shared
        // 누르기부터 놓기까지 실제 앱 이벤트 루프처럼 큐에서 꺼낸 뒤 전달합니다.
        app.postEvent(event, atStart: true)
        let mask = NSEvent.EventTypeMask(rawValue: 1 << event.type.rawValue)
        let queued = try XCTUnwrap(app.nextEvent(matching: mask, until: Date(), inMode: .default, dequeue: true))
        XCTAssertEqual(app.currentEvent?.type, event.type)
        app.sendEvent(queued)
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.02))
    }

    private func assertPressReleased(_ state: GestureState, file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date(timeIntervalSinceNow: ChipPressDecision.maximumHold + 0.5)
        while state.isPressed && Date() < deadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertFalse(state.isPressed, file: file, line: line)
    }
}
