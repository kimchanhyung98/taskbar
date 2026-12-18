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
    func testLaunchFeedbackPreservesTheBadgeAndRemovesOnlyTheLaunchMessage() {
        let message = String(localized: "Preparing to open")
        XCTAssertEqual(ChipLaunchFeedback(isLaunching: true, badgeText: "3").accessibilityStatus, "3, \(message)")
        XCTAssertEqual(ChipLaunchFeedback(isLaunching: true, badgeText: nil).accessibilityStatus, message)
        XCTAssertEqual(ChipLaunchFeedback(isLaunching: false, badgeText: "3").accessibilityStatus, "3")
        XCTAssertEqual(ChipLaunchFeedback(isLaunching: false, badgeText: nil).accessibilityStatus, "")
    }

    private final class GestureState: ObservableObject {
        @Published var isPressed = false
        var activations = 0
        var dragStarts = 0
    }

    private struct GestureProbe: View {
        @ObservedObject var state: GestureState
        var locked = false

        var body: some View {
            Rectangle().fill(Color.blue)
                .frame(width: 200, height: 60)
                .contentShape(Rectangle())
                .chipPressGesture(
                    isPressed: $state.isPressed,
                    onTap: { state.activations += 1 },
                    onDrag: locked
                        ? nil
                        : {
                            state.dragStarts += 1
                            return NSItemProvider(object: "chip" as NSString)
                        }
                )
        }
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

    func testLockedChipAllowsClickAndDoesNotTreatDraggingAsAClick() throws {
        let state = GestureState()
        let window = try makeWindow(content: GestureProbe(state: state, locked: true))
        defer { window.close() }
        let start = NSPoint(x: 150, y: 50)
        let end = NSPoint(x: 190, y: 50)
        try send(mouseEvent(.leftMouseDown, at: start, in: window))
        try send(dragEvent(from: start, to: end, in: window))
        try send(mouseEvent(.leftMouseUp, at: end, in: window))
        assertPressReleased(state)
        XCTAssertEqual(state.dragStarts, 0)
        XCTAssertEqual(state.activations, 0)
        try send(mouseEvent(.leftMouseDown, at: start, in: window))
        try send(mouseEvent(.leftMouseUp, at: start, in: window))
        XCTAssertEqual(state.activations, 1)
        assertPressReleased(state)
    }

    func testLockedLauncherRejectsDragsInsideAndBackIntoIconButAllowsClicks() throws {
        let state = GestureState()
        let window = try makeWindow(content: launcher(state: state, isLaunching: false))
        defer { window.close() }
        let start = NSPoint(x: 140, y: 50)
        let inside = NSPoint(x: 160, y: 50)
        let outside = NSPoint(x: 190, y: 50)
        for point in [inside, outside] {
            try send(mouseEvent(.leftMouseDown, at: start, in: window))
            try send(dragEvent(from: start, to: point, in: window))
            if point == outside { try send(dragEvent(from: outside, to: inside, in: window)) }
            try send(mouseEvent(.leftMouseUp, at: inside, in: window))
            XCTAssertEqual(state.activations, 0)
        }
        try send(mouseEvent(.leftMouseDown, at: start, in: window))
        try send(mouseEvent(.leftMouseUp, at: start, in: window))
        XCTAssertEqual(state.activations, 1)
    }

    func testLauncherIgnoresClicksWhileLaunching() throws {
        let state = GestureState()
        let window = try makeWindow(content: launcher(state: state, isLaunching: true))
        defer { window.close() }
        let point = NSPoint(x: 150, y: 50)
        try send(mouseEvent(.leftMouseDown, at: point, in: window))
        try send(mouseEvent(.leftMouseUp, at: point, in: window))
        XCTAssertEqual(state.activations, 0)
    }

    func testUnlockedLauncherStartsDragWithoutOpeningTheApp() throws {
        let state = GestureState()
        let window = try makeWindow(
            content: launcher(state: state, isLaunching: false) {
                state.dragStarts += 1
                return NSItemProvider(object: "chip" as NSString)
            }
        )
        defer { window.close() }
        try assertDrag(state: state, in: window, tracksPress: false)
        let point = NSPoint(x: 150, y: 50)
        try send(mouseEvent(.leftMouseDown, at: point, in: window))
        try send(mouseEvent(.leftMouseUp, at: point, in: window))
        XCTAssertEqual(state.activations, 1)
    }

    private func launcher(state: GestureState, isLaunching: Bool, onDrag: (() -> NSItemProvider)? = nil) -> LauncherChip
    {
        LauncherChip(
            bundleID: FinderTaskbarPolicy.bundleID,
            isRunning: true,
            isHidden: false,
            isLaunching: isLaunching,
            scale: 1,
            windowEntriesProvider: { [] },
            onActivateWindow: { _ in },
            membershipItems: [],
            onDrag: onDrag,
            onOpen: { _ in state.activations += 1 }
        )
    }

    func testDragStartsWithoutActivatingAndReleasesPress() throws {
        let state = GestureState()
        let window = try makeWindow(content: GestureProbe(state: state))
        defer { window.close() }
        try assertDrag(state: state, in: window)
    }

    private func assertDrag(state: GestureState, in window: NSWindow, tracksPress: Bool = true) throws {
        let app = NSApplication.shared
        let start = NSPoint(x: 150, y: 50)
        let end = NSPoint(x: 190, y: 50)
        try send(mouseEvent(.leftMouseDown, at: start, in: window))
        if tracksPress { XCTAssertTrue(state.isPressed) }
        let drag = try dragEvent(from: start, to: end, in: window)
        var releasePosted = false
        // 드래그를 처리할 시간을 준 뒤 네이티브 추적 루프에 마우스 업을 전달합니다.
        let release: @MainActor @Sendable () -> Void = {
            do {
                let up = try self.mouseEvent(.leftMouseUp, at: end, in: window)
                XCTAssertLessThanOrEqual(drag.timestamp, up.timestamp)
                app.postEvent(up, atStart: true)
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
        try send(drag)
        let releaseDeadline = Date(timeIntervalSinceNow: 1)
        while !releasePosted && Date() < releaseDeadline {
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
        }
        XCTAssertTrue(releasePosted, "드래그 입력은 예약한 마우스 업으로 끝나야 합니다.")
        // 드래그가 시작하지 않은 실패 경로에서도 입력이 다음 테스트에 남지 않게 합니다.
        if let pending = app.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
            try send(pending)
        }

        XCTAssertEqual(state.dragStarts, 1)
        XCTAssertEqual(state.activations, 0)
        if tracksPress { assertPressReleased(state) }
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
        let host = NSHostingView(rootView: content.frame(width: 300, height: 100))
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
