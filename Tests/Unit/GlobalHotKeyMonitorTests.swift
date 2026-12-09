import Carbon.HIToolbox
import XCTest

/// Carbon 호출 순서·설치 및 등록 실패·키 이벤트를 제어하는 대역.
private final class FakeHotKeyBackend: HotKeyBackend {
    var installStatus: OSStatus = noErr
    var registerStatus: OSStatus = noErr
    private(set) var onEvent: ((HotKeyEvent) -> Bool)?
    private(set) var calls: [String] = []
    private(set) var registeredKeyCode: UInt32?
    private(set) var registeredModifiers: UInt32?
    private(set) var registeredHotKeyID: EventHotKeyID?
    private(set) var registeredExclusive: Bool?

    func installHandler(onEvent: @escaping (HotKeyEvent) -> Bool) -> OSStatus {
        calls.append("install")
        if installStatus == noErr { self.onEvent = onEvent }
        return installStatus
    }

    /// 등록 호출별 결과 큐. 새 키 실패 후 이전 키 복원 등을 재현하며, 소진 후 기본 상태 사용.
    var registerStatusQueue: [OSStatus] = []

    func register(keyCode: UInt32, modifiers: UInt32, hotKeyID: EventHotKeyID, exclusive: Bool) -> OSStatus {
        calls.append("register")
        registeredKeyCode = keyCode
        registeredModifiers = modifiers
        registeredHotKeyID = hotKeyID
        registeredExclusive = exclusive
        if !registerStatusQueue.isEmpty { return registerStatusQueue.removeFirst() }
        return registerStatus
    }

    func unregister() { calls.append("unregister") }

    func removeHandler() {
        calls.append("removeHandler")
        onEvent = nil
    }

    func send(_ event: HotKeyEvent) -> Bool { onEvent?(event) ?? false }
}

@MainActor
final class GlobalHotKeyMonitorTests: XCTestCase {
    private let shortcut = GlobalHotKeyShortcut.edgeAutoHideMode

    func testStartInstallsThenRegistersWithShortcutIdentity() {
        let diagnostics = observeDiagnostics()
        let backend = FakeHotKeyBackend()
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}

        XCTAssertEqual(monitor.start(), .registered)
        XCTAssertTrue(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install", "register"])
        XCTAssertEqual(backend.registeredKeyCode, UInt32(kVK_ANSI_D))
        XCTAssertEqual(backend.registeredModifiers, UInt32(optionKey | shiftKey | cmdKey))
        XCTAssertEqual(backend.registeredHotKeyID?.signature, shortcut.signature)
        XCTAssertEqual(backend.registeredHotKeyID?.id, shortcut.id)
        XCTAssertEqual(backend.registeredExclusive, true, "다른 앱이 같은 조합을 사용하면 등록이 실패하도록 단축키를 독점 등록한다")
        XCTAssertEqual(diagnostics.count, 0)
    }

    func testStartMenuRegistrationDispatchesOnlyItsOwnActionAndKeepsIdentityAfterChangingKeys() {
        let stored = StoredHotKeyShortcut(keyCode: 40, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘K")
        let startShortcut = GlobalHotKeyShortcut(startMenu: stored)
        let edgeBackend = FakeHotKeyBackend()
        let startBackend = FakeHotKeyBackend()
        var edgeFired = 0
        var startFired = 0
        let edge = GlobalHotKeyMonitor(shortcut: shortcut, backend: edgeBackend) { edgeFired += 1 }
        let start = GlobalHotKeyMonitor(shortcut: startShortcut, backend: startBackend) { startFired += 1 }
        XCTAssertEqual(edge.start(), .registered)
        XCTAssertEqual(start.start(), .registered)
        XCTAssertNotEqual(startShortcut.id, shortcut.id)

        let edgeEvent = HotKeyEvent.pressed(signature: shortcut.signature, id: shortcut.id)
        let startEvent = HotKeyEvent.pressed(signature: startShortcut.signature, id: startShortcut.id)
        XCTAssertFalse(startBackend.send(edgeEvent))
        XCTAssertTrue(edgeBackend.send(edgeEvent))
        XCTAssertFalse(edgeBackend.send(startEvent))
        XCTAssertTrue(startBackend.send(startEvent))
        drainMainQueue()
        XCTAssertEqual(edgeFired, 1)
        XCTAssertEqual(startFired, 1)

        let changed = GlobalHotKeyShortcut(
            startMenu: StoredHotKeyShortcut(keyCode: 37, carbonModifiers: UInt32(cmdKey | controlKey), glyphs: "⌃⌘L")
        )
        XCTAssertEqual(start.update(shortcut: changed), .registered)
        XCTAssertEqual(startBackend.registeredHotKeyID?.id, startShortcut.id)
        XCTAssertTrue(startBackend.send(startEvent))
        drainMainQueue()
        XCTAssertEqual(startFired, 2)
        XCTAssertEqual(edgeFired, 1)
    }

    func testStartAfterDeliberateStopReRegistersForReal() {
        let backend = FakeHotKeyBackend()
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}

        XCTAssertEqual(monitor.start(), .registered)
        monitor.stop()
        XCTAssertFalse(monitor.isRegistered)

        // 정지 뒤 재시작은 이전 등록 결과를 재사용하지 않고 실제 등록 재시도.
        XCTAssertEqual(monitor.start(), .registered)
        XCTAssertTrue(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install", "register", "unregister", "removeHandler", "install", "register"])
    }

    func testHandlerInstallFailureDoesNotAttemptRegistration() {
        let diagnostics = observeDiagnostics()
        let backend = FakeHotKeyBackend()
        backend.installStatus = OSStatus(paramErr)
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}

        XCTAssertEqual(monitor.start(), .handlerInstallFailed(OSStatus(paramErr)))
        XCTAssertFalse(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install"])
        XCTAssertEqual(diagnostics.count, 1)
    }

    func testRegistrationFailureRollsBackInstalledHandler() {
        let diagnostics = observeDiagnostics()
        let backend = FakeHotKeyBackend()
        backend.registerStatus = OSStatus(eventHotKeyExistsErr)
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}

        XCTAssertEqual(monitor.start(), .registrationFailed(OSStatus(eventHotKeyExistsErr)))
        XCTAssertFalse(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install", "register", "removeHandler"])
        XCTAssertEqual(diagnostics.count, 1)
    }

    func testSecondStartReturnsCachedStatusWithoutRetry() {
        let diagnostics = observeDiagnostics()
        let backend = FakeHotKeyBackend()
        backend.registerStatus = OSStatus(eventHotKeyExistsErr)
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}

        _ = monitor.start()
        let callsAfterFirst = backend.calls
        XCTAssertEqual(diagnostics.count, 1)

        XCTAssertEqual(monitor.start(), .registrationFailed(OSStatus(eventHotKeyExistsErr)))
        XCTAssertEqual(backend.calls, callsAfterFirst)
        XCTAssertEqual(diagnostics.count, 1)
    }

    func testStopUnregistersBeforeRemovingHandlerAndIsIdempotent() {
        let backend = FakeHotKeyBackend()
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        _ = monitor.start()

        monitor.stop()

        XCTAssertFalse(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install", "register", "unregister", "removeHandler"])

        monitor.stop()
        XCTAssertEqual(backend.calls, ["install", "register", "unregister", "removeHandler"])
    }

    func testPreviousInstanceExitRetriesOnlyTheOriginalConflict() {
        let backend = FakeHotKeyBackend()
        backend.registerStatusQueue = [OSStatus(eventHotKeyExistsErr)]
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        XCTAssertEqual(monitor.start(), .registrationFailed(OSStatus(eventHotKeyExistsErr)))

        monitor.previousInstancesDidTerminate(for: shortcut, startImmediately: true)
        XCTAssertTrue(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install", "register", "removeHandler", "install", "register"])
    }

    func testPreviousInstanceExitWhileSuspendedDefersRegistrationUntilStart() {
        let backend = FakeHotKeyBackend()
        backend.registerStatusQueue = [OSStatus(eventHotKeyExistsErr)]
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        _ = monitor.start()
        monitor.stop()

        monitor.previousInstancesDidTerminate(for: shortcut, startImmediately: false)
        XCTAssertFalse(monitor.isRegistered)
        XCTAssertEqual(backend.calls, ["install", "register", "removeHandler"])
        XCTAssertEqual(monitor.start(), .registered)
    }

    func testPreviousInstanceExitPreservesChangedShortcutAndUnrelatedFailure() {
        let backend = FakeHotKeyBackend()
        backend.registerStatusQueue = [OSStatus(eventHotKeyExistsErr)]
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        _ = monitor.start()
        XCTAssertEqual(monitor.update(shortcut: customShortcut), .registered)
        monitor.stop()
        backend.registerStatus = OSStatus(eventHotKeyExistsErr)
        _ = monitor.start()
        let callsAfterChange = backend.calls
        monitor.previousInstancesDidTerminate(for: shortcut, startImmediately: true)
        XCTAssertEqual(monitor.shortcut, customShortcut)
        XCTAssertEqual(backend.calls, callsAfterChange)

        let other = FakeHotKeyBackend()
        other.registerStatus = OSStatus(paramErr)
        let failed = GlobalHotKeyMonitor(shortcut: shortcut, backend: other) {}
        _ = failed.start()
        failed.previousInstancesDidTerminate(for: shortcut, startImmediately: true)
        XCTAssertEqual(failed.start(), .registrationFailed(OSStatus(paramErr)))
        XCTAssertEqual(other.calls, ["install", "register", "removeHandler"])
    }

    func testStopWithoutSuccessfulStartTouchesNothing() {
        let backend = FakeHotKeyBackend()
        backend.installStatus = OSStatus(paramErr)
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        _ = monitor.start()

        monitor.stop()

        XCTAssertEqual(backend.calls, ["install"])
    }

    func testPressedFiresOnceUntilReleasedClearsGate() {
        let backend = FakeHotKeyBackend()
        var fired = 0
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) { fired += 1 }
        _ = monitor.start()

        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        // 담당 단축키의 자동 반복은 소비하되 동작 콜백은 다시 실행하지 않음.
        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        drainMainQueue()
        XCTAssertEqual(fired, 1)

        XCTAssertTrue(backend.send(.released(signature: shortcut.signature, id: shortcut.id)))
        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        drainMainQueue()
        XCTAssertEqual(fired, 2)
        _ = monitor
    }

    func testEventsWithWrongIdentityAreNotHandled() {
        let backend = FakeHotKeyBackend()
        var fired = 0
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) { fired += 1 }
        _ = monitor.start()

        XCTAssertFalse(backend.send(.pressed(signature: 0x1111_1111, id: shortcut.id)))
        XCTAssertFalse(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id &+ 7)))
        XCTAssertFalse(backend.send(.released(signature: 0x1111_1111, id: shortcut.id)))
        drainMainQueue()
        XCTAssertEqual(fired, 0)
        _ = monitor
    }

    func testCallbackQueuedBeforeStopIsDropped() {
        let backend = FakeHotKeyBackend()
        var fired = 0
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) { fired += 1 }
        _ = monitor.start()

        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        monitor.stop()
        drainMainQueue()

        XCTAssertEqual(fired, 0)
    }

    func testCallbackFromPreviousRegistrationIsDroppedAfterStopAndRestart() {
        let backend = FakeHotKeyBackend()
        var fired = 0
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) { fired += 1 }
        XCTAssertEqual(monitor.start(), .registered)

        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        monitor.stop()
        XCTAssertEqual(monitor.start(), .registered)
        drainMainQueue()

        XCTAssertEqual(fired, 0, "등록을 바꾸기 전에 대기 중이던 키 입력은 무시한다")

        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        drainMainQueue()
        XCTAssertEqual(fired, 1)
        XCTAssertTrue(backend.send(.released(signature: shortcut.signature, id: shortcut.id)))
    }

    private var customShortcut: GlobalHotKeyShortcut {
        GlobalHotKeyShortcut(
            stored: StoredHotKeyShortcut(
                keyCode: 40,  // kVK_ANSI_K
                carbonModifiers: UInt32(controlKey | cmdKey),
                glyphs: "⌃⌘K"
            )
        )
    }

    func testUpdateStopsOldThenRegistersNewShortcut() {
        let backend = FakeHotKeyBackend()
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        _ = monitor.start()

        let next = customShortcut
        XCTAssertEqual(monitor.update(shortcut: next), .registered)
        XCTAssertTrue(monitor.isRegistered)
        XCTAssertEqual(monitor.shortcut, next)
        XCTAssertEqual(backend.calls, ["install", "register", "unregister", "removeHandler", "install", "register"])
        XCTAssertEqual(backend.registeredKeyCode, 40)
        XCTAssertEqual(backend.registeredModifiers, UInt32(controlKey | cmdKey))
        XCTAssertEqual(backend.registeredHotKeyID?.signature, shortcut.signature, "키를 바꿔도 단축키의 서명과 ID를 유지한다")
        XCTAssertEqual(backend.registeredHotKeyID?.id, shortcut.id)
    }

    func testUpdateFailureRevertsToPreviousShortcut() {
        let backend = FakeHotKeyBackend()
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) {}
        _ = monitor.start()

        // 새 키가 이미 사용 중이면 이전 단축키를 다시 등록해 복원.
        backend.registerStatusQueue = [OSStatus(eventHotKeyExistsErr)]
        XCTAssertEqual(monitor.update(shortcut: customShortcut), .registrationFailed(OSStatus(eventHotKeyExistsErr)))
        XCTAssertTrue(monitor.isRegistered, "새 단축키 등록이 실패하면 기존 단축키를 복원한다")
        XCTAssertEqual(monitor.shortcut, shortcut)
        XCTAssertEqual(backend.registeredKeyCode, shortcut.keyCode, "마지막으로 등록한 키는 기존 단축키여야 한다")
    }

    func testUpdateDropsPressQueuedUnderOldRegistration() {
        let backend = FakeHotKeyBackend()
        var fired = 0
        let monitor = GlobalHotKeyMonitor(shortcut: shortcut, backend: backend) { fired += 1 }
        _ = monitor.start()

        XCTAssertTrue(backend.send(.pressed(signature: shortcut.signature, id: shortcut.id)))
        _ = monitor.update(shortcut: customShortcut)
        drainMainQueue()

        XCTAssertEqual(fired, 0, "등록을 바꾸기 전에 대기 중이던 키 입력은 무시한다")
    }

    private func drainMainQueue() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1.0)
    }
    private func observeDiagnostics() -> HotKeyDiagnosticCollector {
        let collector = HotKeyDiagnosticCollector()
        let token = TaskbarDiagnostics.observe { diagnostic, _ in collector.record(diagnostic) }
        addTeardownBlock { TaskbarDiagnostics.removeObserver(token) }
        return collector
    }

}

private final class HotKeyDiagnosticCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var failureCount = 0

    func record(_ diagnostic: TelemetryDiagnostic) {
        guard diagnostic == .hotKeyRegistrationFailed else { return }
        lock.lock()
        defer { lock.unlock() }
        failureCount += 1
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return failureCount
    }
}
