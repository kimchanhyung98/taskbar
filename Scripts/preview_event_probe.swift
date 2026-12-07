// PR41 진단용. 제품 코드와 무관한 이벤트 전달 최소 예제이며 검증 뒤 제거.
import AppKit

@MainActor
func probe() -> Bool {
    let app = NSApplication.shared
    if CommandLine.arguments.contains("--prime-event-queue") {
        _ = app.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: false)
    }
    let panel = NSPanel(
        contentRect: .zero,
        styleMask: [.borderless, .nonactivatingPanel],
        backing: .buffered,
        defer: false
    )
    panel.isReleasedWhenClosed = false
    panel.alphaValue = 0
    panel.setFrame(CGRect(x: 400, y: 97, width: 264, height: 192), display: false)
    panel.contentView = NSView(frame: CGRect(x: 0, y: 0, width: 264, height: 192))
    panel.orderFrontRegardless()
    panel.displayIfNeeded()
    defer {
        panel.orderOut(nil)
        panel.close()
    }
    let point = CGPoint(x: 132, y: 96)
    var received: CGPoint?
    var posted = false
    var sameWindow = false
    let timer = Timer(timeInterval: 0.01, repeats: false) { _ in
        MainActor.assumeIsolated {
            let up = NSEvent.mouseEvent(
                with: .leftMouseUp,
                location: point,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 0
            )!
            posted = true
            print(
                "[DEBUG-preview41-min] post pid=\(ProcessInfo.processInfo.processIdentifier) window=\(up.windowNumber) point=\(up.locationInWindow) time=\(up.timestamp)"
            )
            app.postEvent(up, atStart: true)
        }
    }
    RunLoop.main.add(timer, forMode: .eventTracking)
    panel.trackEvents(matching: [.leftMouseUp], timeout: 1, mode: .eventTracking) { event, stop in
        received = event?.locationInWindow
        sameWindow = event?.window === panel
        print(
            "[DEBUG-preview41-min] tracked window=\(String(describing: event?.windowNumber)) point=\(String(describing: received)) time=\(String(describing: event?.timestamp)) cg=\(String(describing: event?.cgEvent?.location)) frame=\(panel.frame)"
        )
        stop.pointee = true
    }
    timer.invalidate()
    return posted && sameWindow && received == point
}
MainActor.assumeIsolated { exit(probe() ? 0 : 1) }
