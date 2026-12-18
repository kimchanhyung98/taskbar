import AppKit
import ApplicationServices
import Foundation
import OSLog

struct ActionExecutionSwitches: Equatable {
    let fastWindowHandleEnabled: Bool
    /// 요소 캐시를 끄면 CG 창 ID 탐색부터 시작.
    let axElementCacheEnabled: Bool
    let chipProbeEnabled: Bool
    let minimizeAppFallbackEnabled: Bool

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        fastWindowHandleEnabled = DebugSwitch.fastWindowHandle.isEnabled(in: environment)
        axElementCacheEnabled = DebugSwitch.axElementCache.isEnabled(in: environment)
        chipProbeEnabled = DebugSwitch.chipProbe.isEnabled(in: environment)
        minimizeAppFallbackEnabled = DebugSwitch.minimizeAppFallback.isEnabled(in: environment)
    }
}

enum WindowPreviewAction: Equatable, Sendable {
    case activate
    case close
}

enum WindowPreviewActionPlan {
    static func containsWindow(pid: pid_t, cgWindowID: CGWindowID, in windows: [[String: Any]]) -> Bool {
        guard pid > 0, cgWindowID != 0 else { return false }
        return windows.contains {
            ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == cgWindowID
                && ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid
        }
    }

    /// 조회 전후에 대상이 그대로일 때만 지정한 동작 수행. 다른 창·앱 동작으로 대체하는 경로는 없음.
    static func execute<Handle>(
        action: WindowPreviewAction,
        isCurrent: () -> Bool,
        capture: () -> Handle?,
        activate: (Handle) -> Bool,
        close: (Handle) -> Bool
    ) -> Bool {
        guard isCurrent(), let handle = capture(), isCurrent() else { return false }
        switch action {
        case .activate: return activate(handle)
        case .close: return close(handle)
        }
    }
}

enum WindowHandleCapturePlan {
    static func requiredCGWindowID(
        requestKind: PlatformActionRequest.ActionKind,
        justUnhid: Bool,
        cgWindowID: CGWindowID?
    ) -> CGWindowID? {
        if requestKind == .closeWindow || (justUnhid && requestKind == .minimizeWindow) { return cgWindowID }
        return nil
    }

    /// 캐시·창 ID(100ms)·제목과 프레임(500ms) 순으로 탐색. 숨김을 방금 해제한 앱은 전환 중인 요소를 피해 마지막 경로 사용.
    static func capture<Handle>(
        cachedEnabled: Bool,
        fastEnabled: Bool,
        cgWindowID: CGWindowID?,
        justUnhid: Bool,
        cached: (CGWindowID) -> Handle?,
        fast: (CGWindowID) -> Handle?,
        fallback: () -> Handle?
    ) -> Handle? {
        if let cgWindowID, !justUnhid {
            if cachedEnabled, let handle = cached(cgWindowID) { return handle }
            if fastEnabled, let handle = fast(cgWindowID) { return handle }
        }
        return fallback()
    }

    /// 최소화 창 활성화에서 핸들을 못 찾으면 실패 처리. 앱 단위 복구는 첫 번째 보이는 창을 올려 다른 창을 조작할 수 있음.
    static func usesAppFallbackAfterCaptureFailure(
        requestKind: PlatformActionRequest.ActionKind,
        isFinderWindow: Bool,
        minimizeAppFallbackEnabled: Bool,
        knownMinimized: Bool
    ) -> Bool {
        guard !isFinderWindow else { return false }
        if requestKind == .minimizeWindow { return minimizeAppFallbackEnabled }
        if requestKind == .activateWindow && knownMinimized { return false }
        return true
    }
}

/// 같은 앱의 다른 창이 모두 최소화된 경우에만 복원 전 앱 활성화 허용.
/// 숨김·소멸 상태도 최소화로 보지 않음. 남아 있는 창이 복원 대상보다 먼저 올라오는 상황 방지.
enum MinimizedRestorePreActivation {
    static func canPreActivate(snapshot: DockSnapshot, target: WindowRecord) -> Bool {
        !snapshot.windows.values.contains {
            $0.pid == target.pid && $0.id != target.id && $0.status != .minimized
        }
    }
}

struct PlatformActionExecutor {
    static func isWindowFrontmost(_ record: WindowRecord) -> Bool {
        guard let targetID = record.cgWindowID, targetID != kCGNullWindowID else { return false }
        let app = AXUIElementCreateApplication(record.pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let reader = AXWindowReader()
        guard let focused = reader.elementAttribute(kAXFocusedWindowAttribute as CFString, from: app, maxAttempts: 1)
        else { return false }
        AXUIElementSetMessagingTimeout(focused, 0.1)
        guard let focusedID = reader.cgWindowID(for: focused, maxAttempts: 1), focusedID == targetID,
            let windows = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        else { return false }
        return LifecycleActionPlanner.isFocusedAndUncovered(
            record,
            focusedWindowID: focusedID,
            windows: windows,
            excludingPID: ProcessInfo.processInfo.processIdentifier
        )
    }

    private let windowExecutor: AccessibilityWindowActionExecutor
    private let switches: ActionExecutionSwitches
    private static let chipProbeLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "ChipProbe")
    private static let postMinimizeActivateDelayMicroseconds: useconds_t = 50_000

    init(
        switches: ActionExecutionSwitches = ActionExecutionSwitches(),
        onRestore: (@Sendable (pid_t, CGWindowID) -> Void)? = nil
    ) {
        self.switches = switches
        windowExecutor = AccessibilityWindowActionExecutor(
            chipProbeEnabled: switches.chipProbeEnabled,
            onRestore: onRestore
        )
    }

    /// 복원 애니메이션 중에는 AX 목록에서 창이 잠시 빠질 수 있어 같은 PID와 창 번호로만 다시 조회.
    static func recoverRestoredWindow(
        pid: pid_t,
        windowID: CGWindowID,
        currentTopology: @MainActor @Sendable () -> ScreenTopologySnapshot
    ) async -> AXWindowFrameWriteResult? {
        let reader = AXWindowReader()
        let deadline = ProcessInfo.processInfo.systemUptime + 0.9
        repeat {
            guard !Task.isCancelled else { return nil }
            if let handle = reader.captureHandle(forPID: pid, cgWindowID: windowID),
                reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element, maxAttempts: 1) == false,
                let frame = reader.frame(of: handle.element, messagingTimeout: 0.1)
            {
                var displayCount: UInt32 = 0
                guard CGGetDisplaysWithRect(frame, 0, nil, &displayCount) == .success, displayCount == 0,
                    reader.boolAttribute("AXFullScreen" as CFString, from: handle.element, maxAttempts: 1) != true,
                    reader.matchesCGWindowID(windowID, element: handle.element, messagingTimeout: 0.1) == true
                else { return nil }
                // 복원을 기다리는 중 같은 개수의 화면이 교체되거나 재배치될 수 있어 쓰기 직전에 다시 조회.
                let snapshot = await currentTopology()
                guard !Task.isCancelled,
                    snapshot.physicalDisplayCount == snapshot.attributionTable.displays.count,
                    let target = WindowDisplayMove.recoveryFrame(window: frame, table: snapshot.attributionTable)
                else { return nil }
                return reader.setFrame(
                    target,
                    for: handle.element,
                    verificationTolerance: 0,
                    onlyIfCurrentMatches: frame
                )
            }
            do {
                try await Task.sleep(nanoseconds: 50_000_000)
            } catch {
                return nil
            }
        } while ProcessInfo.processInfo.systemUptime < deadline
        return nil
    }

    @discardableResult
    func showRunningApplication(_ app: NSRunningApplication) -> Bool {
        windowExecutor.activateAppWithWindowRecovery(app)
    }

    func activateWindowlessPreviewApp(
        pid: pid_t,
        actionID: String,
        processStart: timeval,
        isCurrent: () -> Bool
    ) -> Bool {
        guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: pid),
            app.activationPolicy == .regular, actionID == "app-" + (app.bundleIdentifier ?? "unbundled-\(pid)")
        else { return false }
        return windowExecutor.activateAppWithWindowRecovery(app) {
            guard isCurrent(), !app.isTerminated, let start = ProcessLiveness.startTime(pid: pid) else {
                return false
            }
            return start.tv_sec == processStart.tv_sec && start.tv_usec == processStart.tv_usec
        }
    }

    /// 창 없는 앱 카드의 종료는 누른 뒤에도 같은 프로세스이고 실제 AX 창 수가 0일 때만 요청.
    func quitWindowlessPreviewApp(pid: pid_t, actionID: String, processStart: timeval, isCurrent: () -> Bool) -> Bool {
        guard AXIsProcessTrusted(), let app = NSRunningApplication(processIdentifier: pid),
            app.activationPolicy == .regular, pid != ProcessInfo.processInfo.processIdentifier,
            actionID == "app-" + (app.bundleIdentifier ?? "unbundled-\(pid)"),
            !FinderTaskbarPolicy.isFinder(app.bundleIdentifier),
            app.bundleIdentifier.map(TaskbarIdentity.isAppBundleID) != true
        else { return false }
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, 0.2)
        var count: CFIndex = 0
        guard isCurrent(), !app.isTerminated, let start = ProcessLiveness.startTime(pid: pid),
            start.tv_sec == processStart.tv_sec, start.tv_usec == processStart.tv_usec,
            AXUIElementGetAttributeValueCount(element, kAXWindowsAttribute as CFString, &count) == .success,
            count == 0, isCurrent()
        else { return false }
        return app.terminate()
    }

    /// 미리보기에서 누른 실제 창만 처리. AX 창 번호 탐색 실패 시 앱 활성화나 제목 검색으로 대체하지 않음.
    func executePreviewAction(
        _ action: WindowPreviewAction,
        pid: pid_t,
        cgWindowID: CGWindowID,
        processStart: timeval,
        knownMinimized: Bool,
        isCurrent: () -> Bool
    ) -> Bool {
        guard pid > 0, cgWindowID != 0, AXIsProcessTrusted() else { return false }
        func current() -> Bool {
            guard isCurrent(), let start = ProcessLiveness.startTime(pid: pid),
                start.tv_sec == processStart.tv_sec, start.tv_usec == processStart.tv_usec,
                // 단일 창 옵션은 최소화·숨김 창을 누락할 수 있어 전체 목록에서 같은 PID와 창 번호 대조.
                let windows = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]]
            else { return false }
            return WindowPreviewActionPlan.containsWindow(pid: pid, cgWindowID: cgWindowID, in: windows)
        }
        return WindowPreviewActionPlan.execute(
            action: action,
            isCurrent: current,
            capture: {
                if switches.axElementCacheEnabled,
                    let handle = windowExecutor.captureHandleFromCache(cgWindowID, pid: pid, title: nil, bounds: nil)
                {
                    return handle
                }
                guard switches.fastWindowHandleEnabled else { return nil }
                return windowExecutor.captureHandleByCGWindowID(cgWindowID, pid: pid, title: nil, bounds: nil)
            },
            activate: {
                windowExecutor.activatePreviewWindow(
                    $0,
                    cgWindowID: cgWindowID,
                    knownMinimized: knownMinimized,
                    isCurrent: current
                )
            },
            close: { windowExecutor.closePreviewWindow($0, cgWindowID: cgWindowID, isCurrent: current) }
        )
    }

    /// 요청 스냅샷에서 해당 창을 찾고 창 단위 또는 앱 단위 동작 수행.
    @discardableResult
    func execute(
        _ request: PlatformActionRequest,
        snapshot: DockSnapshot,
        forcedMinimizedPrior: Bool,
        onHandoffActivePrediction: ((WindowID) -> Void)?
    ) -> Bool {
        guard let windowID = request.windowID,
            let record = snapshot.windows[windowID]
        else {
            return false
        }
        // 직전 최소화 요청은 복원 순서를 선택하는 긍정 신호로만 사용. 이미 복원된 창의 최소화 해제는 상태 변화 없음.
        let effectiveKnownMinimized = forcedMinimizedPrior || record.status == .minimized

        if record.id.rawValue.hasPrefix("app-") {
            return executeAppFallback(request: request, record: record)
        }

        // 새 창은 창 핸들 없이 앱에 Command-N 전달.
        if request.kind == .newWindow {
            return performNewWindow(record: record)
        }

        if request.kind == .hideApp || request.kind == .quitApp {
            return executeAppFallback(request: request, record: record)
        }

        let isFinderWindow = FinderWindowRules.isFinder(bundleIdentifier: record.bundleIdentifier)

        // 다른 앱의 보이는 창으로 전환할 때만 AX 탐색 전 포커스 지정.
        // 숨김·최소화·최소화 진행 중인 창은 먼저 전환하면 같은 앱의 다른 창이 올라올 수 있어 제외.
        if request.kind == .activateWindow,
            !forcedMinimizedPrior,
            let cgWindowID = record.cgWindowID,
            record.status == .active || record.status == .inactive,
            NSRunningApplication(processIdentifier: record.pid)?.isActive != true
        {
            windowExecutor.focusWindowEarly(pid: record.pid, cgWindowID: cgWindowID)
            ClickLatencyTrace.mark(windowID: request.windowID?.rawValue, "earlyFocus")
        }

        var justUnhid = false
        if isFinderWindow || request.kind == .activateWindow,
            let app = NSRunningApplication(processIdentifier: record.pid), app.isHidden
        {
            _ = app.unhide()
            let deadline = Date().addingTimeInterval(0.2)
            while app.isHidden, Date() < deadline { usleep(20_000) }
            justUnhid = true
        }

        let target = AccessibilityWindowActionExecutor.WindowTarget(
            pid: record.pid,
            title: record.title,
            bounds: record.bounds,
            requiredCGWindowID: WindowHandleCapturePlan.requiredCGWindowID(
                requestKind: request.kind,
                justUnhid: justUnhid,
                cgWindowID: record.cgWindowID
            )
        )
        // 숨김 해제 직후에는 AX 요소가 전환 중일 수 있어 캐시·창 ID 경로를 건너뛰고 재시도 가능한 탐색 사용.
        var captureTier = "none"
        let handle = WindowHandleCapturePlan.capture(
            cachedEnabled: switches.axElementCacheEnabled,
            fastEnabled: switches.fastWindowHandleEnabled,
            cgWindowID: record.cgWindowID,
            justUnhid: justUnhid,
            cached: {
                let h = windowExecutor.captureHandleFromCache(
                    $0,
                    pid: record.pid,
                    title: record.title,
                    bounds: record.bounds
                )
                if h != nil { captureTier = "cached" }
                return h
            },
            fast: {
                let h = windowExecutor.captureHandleByCGWindowID(
                    $0,
                    pid: record.pid,
                    title: record.title,
                    bounds: record.bounds
                )
                if h != nil { captureTier = "fast" }
                return h
            },
            fallback: {
                let h = windowExecutor.captureHandle(
                    for: target,
                    attempts: isFinderWindow || justUnhid ? 3 : 1,
                    retryIntervalMicroseconds: isFinderWindow || justUnhid ? 150_000 : 0
                )
                if h != nil { captureTier = "fallback" }
                return h
            }
        )
        ClickLatencyTrace.mark(windowID: request.windowID?.rawValue, "handle", detail: captureTier)

        guard let handle else {
            guard
                WindowHandleCapturePlan.usesAppFallbackAfterCaptureFailure(
                    requestKind: request.kind,
                    isFinderWindow: isFinderWindow,
                    minimizeAppFallbackEnabled: switches.minimizeAppFallbackEnabled,
                    knownMinimized: effectiveKnownMinimized
                )
            else {
                return false
            }
            return executeAppFallback(request: request, record: record)
        }

        func recaptureAfterUnhide() -> AccessibilityWindowActionExecutor.WindowHandle? {
            guard justUnhid else { return nil }
            usleep(100_000)
            return windowExecutor.captureHandle(for: target, attempts: 2, retryIntervalMicroseconds: 100_000)
        }

        switch request.kind {
        case .activateWindow:
            return windowExecutor.activate(
                handle,
                requiresFocusedConfirmation: isFinderWindow,
                knownCGWindowID: record.cgWindowID,
                knownMinimized: effectiveKnownMinimized,
                preActivateForRestore: effectiveKnownMinimized
                    && MinimizedRestorePreActivation.canPreActivate(snapshot: snapshot, target: record),
                awaitOnScreenBeforeFocus: forcedMinimizedPrior
            )
        case .minimizeWindow:
            let handoff = beginHandoff(
                handle: handle,
                record: record,
                snapshot: snapshot,
                onHandoffActivePrediction: onHandoffActivePrediction,
                patience: .minimize
            )
            let preSwitched = handoff.preSwitched

            func finishMinimize(_ exec: AccessibilityWindowActionExecutor.ActionExecution) -> Bool {
                if exec.success { finishHandoff(handoff) }
                if switches.chipProbeEnabled {
                    Self.chipProbeLogger.info(
                        "minimize-exec-result windowID=\(request.windowID?.rawValue ?? "nil", privacy: .public) success=\(exec.success, privacy: .public) preSwitched=\(preSwitched, privacy: .public) mechanism=\(exec.mechanism, privacy: .public) verifiedMinimized=\(String(describing: exec.verifiedMinimized), privacy: .public)"
                    )
                }
                return exec.success
            }

            let minExec = windowExecutor.minimize(handle)
            if minExec.success {
                return finishMinimize(minExec)
            }
            if let retryHandle = recaptureAfterUnhide() {
                return finishMinimize(windowExecutor.minimize(retryHandle))
            }
            // 복원 애니메이션 중 앱이 최소화 속성 쓰기와 버튼 요청을 무시할 수 있어 실패한 경우만 120ms 간격으로 최대 8회 재시도.
            // 약 887ms인 Finder 복원 애니메이션도 포함. 끝까지 실패하면 낙관적 상태 해제.
            if minExec.verifiedMinimized != true {
                for attempt in 1...8 {
                    usleep(120_000)
                    let retryExec = windowExecutor.minimize(handle)
                    if switches.chipProbeEnabled {
                        Self.chipProbeLogger.info(
                            "minimize-retry attempt=\(attempt, privacy: .public) windowID=\(request.windowID?.rawValue ?? "nil", privacy: .public) success=\(retryExec.success, privacy: .public) mechanism=\(retryExec.mechanism, privacy: .public) verifiedMinimized=\(String(describing: retryExec.verifiedMinimized), privacy: .public)"
                        )
                    }
                    if retryExec.success {
                        return finishMinimize(retryExec)
                    }
                }
            }
            return finishMinimize(minExec)
        case .closeWindow:
            // 전면 창 닫기에도 최소화와 같은 인계 절차 적용. AppKit이 같은 앱의 다음 창을 먼저 올리는 상황 방지.
            let handoff = beginHandoff(
                handle: handle,
                record: record,
                snapshot: snapshot,
                onHandoffActivePrediction: onHandoffActivePrediction,
                patience: .close
            )
            if !windowExecutor.close(handle) {
                guard let retryHandle = recaptureAfterUnhide(), windowExecutor.close(retryHandle) else { return false }
            }
            finishHandoff(handoff)
            return true
        case .hideApp, .quitApp:
            return executeAppFallback(request: request, record: record)
        case .newWindow:
            return performNewWindow(record: record)
        }
    }

    private struct Handoff {
        var targetPID: pid_t?
        var windowID: CGWindowID?
        var preSwitched = false
    }

    /// 최소화는 애니메이션 지연을 줄이도록 비활성 대기를 100ms로 제한. 닫기는 바쁜 Finder의 100~400ms 응답을 고려해 500ms 허용.
    struct HandoffPatience {
        let focusedReadBudget: TimeInterval
        let deactivationCap: TimeInterval
        static let minimize = HandoffPatience(focusedReadBudget: 0, deactivationCap: 0.1)
        static let close = HandoffPatience(focusedReadBudget: 0.5, deactivationCap: 0.5)
    }

    /// 전면 앱의 키 창이 화면에서 사라지기 전 바로 아래 창에 전면 상태 인계.
    private func beginHandoff(
        handle: AccessibilityWindowActionExecutor.WindowHandle,
        record: WindowRecord,
        snapshot: DockSnapshot,
        onHandoffActivePrediction: ((WindowID) -> Void)?,
        patience: HandoffPatience
    ) -> Handoff {
        let verdict = windowExecutor.findBackgroundActivationTarget(
            for: handle,
            record: record,
            snapshot: snapshot,
            focusedReadBudget: patience.focusedReadBudget
        )
        // 연속 클릭이 이전 상태를 읽지 않도록 실제 최소화·닫기 전에 활성화 예측 전달. 실패한 예측은 다음 스냅샷에서 정정.
        switch verdict {
        case .switchTo(_, _, let windowID), .siblingTakesOver(let windowID):
            onHandoffActivePrediction?(windowID)
        case .none:
            break
        }
        var handoff = Handoff()
        if case .switchTo(let pid, let wid, _) = verdict {
            handoff.targetPID = pid
            handoff.windowID = wid
            handoff.preSwitched = windowExecutor.switchFrontmostForHandoff(
                toPID: pid,
                windowID: wid,
                awaitingDeactivationOf: handle.pid,
                deactivationCap: patience.deactivationCap
            )
        }
        return handoff
    }

    /// 원래 창이 사라진 뒤 인계 대상 창을 키 창으로 지정. 사전 전환이 불가능했으면 해당 앱만 활성화.
    private func finishHandoff(_ handoff: Handoff) {
        if handoff.preSwitched, let targetPID = handoff.targetPID, let handoffWindowID = handoff.windowID {
            windowExecutor.makeKeyAfterHandoff(pid: targetPID, windowID: handoffWindowID)
        }
        if !handoff.preSwitched, let targetPID = handoff.targetPID {
            usleep(Self.postMinimizeActivateDelayMicroseconds)
            let activated =
                NSRunningApplication(processIdentifier: targetPID)?
                .activate(options: [.activateIgnoringOtherApps]) ?? false
            if switches.chipProbeEnabled {
                Self.chipProbeLogger.info(
                    "postactivate-background-fallback pid=\(targetPID, privacy: .public) activated=\(activated, privacy: .public)"
                )
            }
        }
    }

    /// 창 핸들이 필요 없는 앱 단위 요청 실행. 닫기는 앱 전체에 대체 적용하지 않음.
    private func executeAppFallback(request: PlatformActionRequest, record: WindowRecord) -> Bool {
        let runningApp = NSRunningApplication(processIdentifier: record.pid)

        switch request.kind {
        case .activateWindow:
            guard let runningApp else { return false }
            return showRunningApplication(runningApp)
        case .minimizeWindow, .hideApp:
            return runningApp?.hide() ?? false
        case .closeWindow:
            return false
        case .quitApp:
            return runningApp?.terminate() ?? false
        case .newWindow:
            return performNewWindow(record: record)
        }
    }

    /// 대상 앱을 활성화한 뒤 해당 PID에 Command-N 전달. 앱의 키 바인딩에 따라 새 창 또는 새 문서가 열림.
    private func performNewWindow(record: WindowRecord) -> Bool {
        guard let runningApp = NSRunningApplication(processIdentifier: record.pid) else { return false }
        runningApp.activate(options: [.activateIgnoringOtherApps])
        // 앱이 전면 전환을 처리할 시간을 준 뒤 키 입력 전달.
        usleep(80_000)
        return postCommandN(toPID: record.pid)
    }

    private func postCommandN(toPID pid: pid_t) -> Bool {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        let keyN: CGKeyCode = 45  // kVK_ANSI_N
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: keyN, keyDown: true),
            let keyUp = CGEvent(keyboardEventSource: source, virtualKey: keyN, keyDown: false)
        else {
            return false
        }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.postToPid(pid)
        keyUp.postToPid(pid)
        return true
    }
}
