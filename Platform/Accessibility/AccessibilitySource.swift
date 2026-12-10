import AppKit
import ApplicationServices
import Foundation
import OSLog

final class AccessibilitySource {
    private static let logger = Logger(
        subsystem: DockWindowEligibilityPolicy.selfBundleIdentifier,
        category: "WindowFiltering"
    )

    private let reader = AXWindowReader()
    private let eligibilityPolicy = DockWindowEligibilityPolicy()
    private var previousWindowKindsBySignature: [String: SystemObservation.ObservationKind] = [:]
    private var previousObservationsBySignature: [String: SystemObservation] = [:]
    private var previousHiddenSignatures: Set<String> = []

    /// AX 접근이 가능한 실행 앱만 조사. Finder는 별도 관찰기에서 처리.
    func observe() -> [SystemObservation] {
        guard AXIsProcessTrusted() else { return [] }
        let now = Date()

        let apps = Array(
            NSWorkspace.shared.runningApplications.filter {
                !$0.isTerminated
                    && $0.activationPolicy != .prohibited
                    && FinderWindowRules.isFinder(bundleIdentifier: $0.bundleIdentifier) == false
            }
        )
        let scannedPIDs = Set(apps.map(\.processIdentifier))

        var observations: [SystemObservation] = []
        var currentHiddenSignatures: Set<String> = []

        for app in apps {
            let appObservations = observeWindows(for: app, now: now)
            observations.append(contentsOf: appObservations)

            for observation in appObservations {
                if observation.kind == .hidden {
                    currentHiddenSignatures.insert(observationSignature(observation))
                }
            }
        }

        var nextKindsBySignature: [String: SystemObservation.ObservationKind] = [:]
        var nextObservationsBySignature: [String: SystemObservation] = [:]
        for observation in observations {
            let signature = observationSignature(observation)
            nextKindsBySignature[signature] = ObservationKindMergeRule.preferred(
                nextKindsBySignature[signature],
                observation.kind
            )
            nextObservationsBySignature[signature] = observation
        }

        // 이번에 조사한 PID에서 이전 창 서명이 사라졌을 때만 소멸 관찰 생성.
        for (signature, previous) in previousObservationsBySignature
        where nextObservationsBySignature[signature] == nil && scannedPIDs.contains(previous.pid) {
            observations.append(
                SystemObservation(
                    timestamp: now,
                    kind: .disappeared,
                    source: previous.source,
                    pid: previous.pid,
                    bundleIdentifier: previous.bundleIdentifier,
                    cgWindowID: previous.cgWindowID,
                    title: previous.title,
                    appName: previous.appName,
                    bounds: previous.bounds,
                    isMinimized: previous.isMinimized,
                    isFocusedWindow: false
                )
            )
        }

        previousWindowKindsBySignature = nextKindsBySignature
        previousObservationsBySignature = nextObservationsBySignature
        previousHiddenSignatures = currentHiddenSignatures
        return observations
    }

    /// 창 역할·크기와 앱 적격 정책을 통과한 창에서 최소화·숨김·숨김 해제 변화를 구분.
    private func observeWindows(for app: NSRunningApplication, now: Date) -> [SystemObservation] {
        let isAppHidden = app.isHidden

        return reader.windows(for: app).compactMap { window in
            let title = window.title
            guard title != nil else { return nil }
            let axDecision = AXTaskbarWindowRules.decision(
                role: window.role,
                subrole: window.subrole,
                bounds: window.bounds
            )
            guard axDecision.isAccepted else { return nil }
            logUnconfirmedWindowIfNeeded(axDecision, window: window, app: app)

            let decision = eligibilityPolicy.evaluate(
                DockWindowEligibilityPolicy.Candidate(
                    bundleIdentifier: app.bundleIdentifier,
                    appName: app.localizedName ?? "",
                    title: title,
                    subrole: window.subrole,
                    bounds: window.bounds,
                    alpha: nil,
                    activationPolicy: app.activationPolicy,
                    executablePath: app.executableURL?.path
                )
            )
            guard decision == .keep else { return nil }

            let baseObservation = SystemObservation(
                timestamp: now,
                kind: .unchanged,
                source: .accessibility,
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                cgWindowID: window.cgWindowID,
                title: title,
                appName: app.localizedName,
                bounds: window.bounds,
                isMinimized: window.isMinimized,
                isFocusedWindow: window.isFocusedWindow
            )
            let signature = observationSignature(baseObservation)
            let previousKind = previousWindowKindsBySignature[signature]
            let wasHidden = previousHiddenSignatures.contains(signature)
            let kind: SystemObservation.ObservationKind

            if window.isMinimized {
                kind = .minimized
            } else if isAppHidden {
                kind = .hidden
            } else if wasHidden || previousKind == .hidden {
                kind = .unhidden
            } else {
                kind = .unchanged
            }

            return SystemObservation(
                timestamp: now,
                kind: kind,
                source: .accessibility,
                pid: app.processIdentifier,
                bundleIdentifier: app.bundleIdentifier,
                cgWindowID: window.cgWindowID,
                title: title,
                appName: app.localizedName,
                bounds: window.bounds,
                isMinimized: window.isMinimized,
                isFocusedWindow: window.isFocusedWindow
            )
        }
    }

    private func logUnconfirmedWindowIfNeeded(
        _ decision: AXTaskbarWindowRules.Decision,
        window: AXWindowSnapshot,
        app: NSRunningApplication
    ) {
        guard decision == .unconfirmedMainWindow else { return }
        Self.logger.debug(
            "Admitting AXWindow with missing subrole app=\(app.localizedName ?? "", privacy: .public) bundle=\(app.bundleIdentifier ?? "", privacy: .public) title=\(window.title ?? "", privacy: .public)"
        )
    }

    /// CG 창 번호가 없는 관찰도 대조할 수 있도록 PID·제목·반올림한 프레임으로 식별.
    private func observationSignature(_ observation: SystemObservation) -> String {
        let title = observation.title?.lowercased() ?? "<untitled>"
        let frame =
            observation.bounds.map {
                "\($0.origin.x.rounded()):\($0.origin.y.rounded()):\($0.width.rounded()):\($0.height.rounded())"
            } ?? "<unknown>"
        return "\(observation.pid)|\(title)|\(frame)"
    }
}

struct AccessibilityWindowActionExecutor {
    private let reader: AXWindowReader
    private let chipProbeEnabled: Bool
    private static let chipProbeLogger = Logger(subsystem: TaskbarIdentity.bundleID, category: "ChipProbe")

    init(reader: AXWindowReader = AXWindowReader(), chipProbeEnabled: Bool = false) {
        self.reader = reader
        self.chipProbeEnabled = chipProbeEnabled
    }

    struct ActionExecution {
        let success: Bool
        let mechanism: String
        let verifiedMinimized: Bool?
    }

    struct WindowTarget {
        let pid: Int32
        let title: String?
        let bounds: CGRect?
        let requiredCGWindowID: CGWindowID?

        init(pid: Int32, title: String?, bounds: CGRect?, requiredCGWindowID: CGWindowID? = nil) {
            self.pid = pid
            self.title = title
            self.bounds = bounds
            self.requiredCGWindowID = requiredCGWindowID
        }
    }

    struct WindowHandle {
        let pid: Int32
        let title: String?
        let bounds: CGRect?
        fileprivate let element: AXUIElement
    }

    /// 조사 때 저장한 AX 요소의 CG 창 ID만 50ms 안에 확인해 재사용.
    /// 최소화 창은 포커스·주 창 조회로 찾기 어려우므로 100ms ID 탐색과 500ms 목록 조회에 앞서 시도.
    func captureHandleFromCache(
        _ cgWindowID: CGWindowID,
        pid: Int32,
        title: String?,
        bounds: CGRect?
    ) -> WindowHandle? {
        guard let element = AXElementCache.shared.element(pid: pid, cgWindowID: cgWindowID) else {
            return nil
        }
        switch reader.matchesCGWindowID(cgWindowID, element: element, messagingTimeout: 0.05) {
        case .some(true):
            // 재탐색에 쓸 제목·프레임은 스냅샷에서 보충. 둘 다 없으면 여러 창 사이에서 대상을 구별할 수 없음.
            return WindowHandle(pid: pid, title: title, bounds: bounds, element: element)
        case .some(false):
            // ID가 바뀐 요소만 캐시에서 폐기.
            AXElementCache.shared.remove(pid: pid, cgWindowID: cgWindowID)
            return nil
        case .none:
            // 통신 실패 시 캐시는 보존하고 이번 요청만 다음 탐색 경로로 전달.
            return nil
        }
    }

    /// 창 번호로 얻은 핸들에 스냅샷 정보를 더해 이후 재탐색에 사용.
    func captureHandleByCGWindowID(
        _ cgWindowID: CGWindowID,
        pid: Int32,
        title: String?,
        bounds: CGRect?
    ) -> WindowHandle? {
        guard
            let handle = reader.captureHandle(
                forPID: pid,
                cgWindowID: cgWindowID,
                messagingTimeout: 0.1
            )
        else { return nil }
        return Self.fastHandle(
            from: handle,
            target: WindowTarget(pid: pid, title: title, bounds: bounds)
        )
    }

    /// 미리보기 동작은 현재 AX 요소의 PID와 CG 창 ID가 모두 일치할 때만 허용.
    private func matchesPreviewWindow(
        _ handle: WindowHandle,
        cgWindowID: CGWindowID,
        retryTimeout: TimeInterval = 0
    ) -> Bool {
        AXUIElementSetMessagingTimeout(handle.element, 0.05)
        let deadline = ProcessInfo.processInfo.systemUptime + retryTimeout
        repeat {
            var pid: pid_t = 0
            guard AXUIElementGetPid(handle.element, &pid) == .success, pid == handle.pid else { return false }
            if let actual = reader.cgWindowID(for: handle.element, maxAttempts: 1) { return actual == cgWindowID }
            // 복원·포커스 전환 직후 창 번호 조회만 일시 실패할 수 있음. 다른 번호가 읽히면 재시도하지 않음.
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            usleep(10_000)
        } while true
    }

    /// 제목·프레임 재탐색 없이 현재 대표 창의 요소를 복원하고 그 창에만 포커스 요청.
    func activatePreviewWindow(
        _ handle: WindowHandle,
        cgWindowID: CGWindowID,
        knownMinimized: Bool,
        isCurrent: () -> Bool
    ) -> Bool {
        func valid() -> Bool {
            isCurrent() && matchesPreviewWindow(handle, cgWindowID: cgWindowID, retryTimeout: 0.6) && isCurrent()
        }
        guard valid(), let app = NSRunningApplication(processIdentifier: handle.pid), !app.isTerminated else {
            return false
        }
        if app.isHidden {
            _ = app.unhide()
            // 요청 반환값과 실제 숨김 해제 시점이 다를 수 있어 확인된 상태로 다음 동작 허용.
            let deadline = ProcessInfo.processInfo.systemUptime + 0.3
            while NSRunningApplication(processIdentifier: handle.pid)?.isHidden == true {
                guard isCurrent(), ProcessInfo.processInfo.systemUptime < deadline else { return false }
                usleep(10_000)
            }
            guard valid() else { return false }
        }
        if knownMinimized || reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element) == true {
            guard valid(), setMinimized(false, for: handle) else { return false }
            // 다른 Space의 복원 창은 현재 화면에 나타나지 않아도 정확한 ID로 포커스 전환을 계속 시도.
            _ = waitForWindowOnScreen(cgWindowID)
        }
        guard valid() else { return false }
        _ = AXUIElementSetAttributeValue(handle.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        guard valid() else { return false }
        let focused = postSkyLightWindowFocus(pid: handle.pid, windowID: cgWindowID)
        guard valid() else { return false }
        let raised = AXUIElementPerformAction(handle.element, kAXRaiseAction as CFString) == .success
        guard focused || raised else { return false }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.3
        let appElement = AXUIElementCreateApplication(handle.pid)
        AXUIElementSetMessagingTimeout(appElement, 0.05)
        repeat {
            guard valid() else { return false }
            if NSRunningApplication(processIdentifier: handle.pid)?.isActive == true,
                let focusedWindow = reader.elementAttribute(
                    kAXFocusedWindowAttribute as CFString,
                    from: appElement,
                    maxAttempts: 1
                ),
                CFEqual(focusedWindow, handle.element)
            {
                return true
            }
            usleep(20_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    /// 닫기 버튼을 읽은 뒤 대상을 다시 검증하고 한 번만 누름. 응답 지연에도 다른 탭에 재전송하지 않음.
    func closePreviewWindow(_ handle: WindowHandle, cgWindowID: CGWindowID, isCurrent: () -> Bool) -> Bool {
        func valid() -> Bool { isCurrent() && matchesPreviewWindow(handle, cgWindowID: cgWindowID) && isCurrent() }
        guard valid(),
            let button = reader.elementAttribute(
                kAXCloseButtonAttribute as CFString,
                from: handle.element,
                maxAttempts: 1
            )
        else { return false }
        AXUIElementSetMessagingTimeout(button, 0.1)
        guard valid() else { return false }
        return AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
    }

    static func fastHandle(from handle: AXWindowHandle, target: WindowTarget) -> WindowHandle {
        return WindowHandle(
            pid: target.pid,
            title: target.title,
            bounds: target.bounds,
            element: handle.element
        )
    }

    func activateAppWithWindowRecovery(_ app: NSRunningApplication, isCurrent: () -> Bool = { true }) -> Bool {
        guard !app.isTerminated, isCurrent() else { return false }
        if app.isHidden { _ = app.unhide() }
        let finder = FinderWindowRules.isFinder(bundleIdentifier: app.bundleIdentifier)
        let windows = reader.inventoryWindows(forPID: app.processIdentifier, messagingTimeout: 0.3).windowsOrEmpty
            .filter {
                !finder
                    || FinderWindowRules.isTrackable(
                        title: $0.title,
                        role: $0.role,
                        subrole: $0.subrole,
                        bounds: $0.bounds,
                        isMinimized: $0.isMinimized
                    )
            }
        guard isCurrent() else { return false }
        if let window = windows.first(where: { $0.isFocusedWindow && !$0.isMinimized })
            ?? windows.first(where: { !$0.isMinimized }) ?? windows.first
        {
            let handle = WindowHandle(
                pid: window.pid,
                title: window.title,
                bounds: window.bounds,
                element: window.element
            )
            return activate(
                handle,
                requiresFocusedConfirmation: finder,
                knownCGWindowID: window.cgWindowID,
                knownMinimized: window.isMinimized
            )
        }
        if finder {
            FinderNewWindowOpener.openNewWindow()
            return true
        }
        guard let url = app.bundleURL else { return false }
        NSWorkspace.shared.openApplication(
            at: url,
            configuration: AppLaunchOpenConfiguration.make(),
            completionHandler: nil
        )
        return true
    }

    /// CG 창 번호로 찾지 못한 경우 제목·프레임이 유일하게 일치하는 창으로 핸들 구성.
    func captureHandle(
        for target: WindowTarget,
        attempts: Int = 1,
        retryIntervalMicroseconds: useconds_t = 0
    ) -> WindowHandle? {
        guard
            let handle = reader.captureHandle(
                for: AXWindowTarget(
                    pid: target.pid,
                    title: target.title,
                    bounds: target.bounds,
                    requiredCGWindowID: target.requiredCGWindowID
                ),
                attempts: attempts,
                retryIntervalMicroseconds: retryIntervalMicroseconds,
                messagingTimeout: 0.5
            )
        else {
            return nil
        }
        return WindowHandle(
            pid: target.pid,
            title: handle.title,
            bounds: handle.bounds,
            element: handle.element
        )
    }

    /// AX 최소화 속성 변경 후 확인. 미반영 시 최소화 버튼을 눌러 다시 확인.
    func minimize(_ handle: WindowHandle) -> ActionExecution {
        if chipProbeEnabled {
            // 진단을 켠 경우에만 클릭 경로에서 AX 속성을 추가 조회.
            let role = reader.stringAttribute(kAXRoleAttribute as CFString, from: handle.element, maxAttempts: 1)
            let subrole = reader.stringAttribute(kAXSubroleAttribute as CFString, from: handle.element, maxAttempts: 1)
            let hasMinimizeButton =
                axElementAttribute(kAXMinimizeButtonAttribute as CFString, from: handle.element) != nil
            let currentMinimized = reader.boolAttribute(
                kAXMinimizedAttribute as CFString,
                from: handle.element,
                maxAttempts: 1
            )
            var minimizedSettable: DarwinBoolean = false
            _ = AXUIElementIsAttributeSettable(handle.element, kAXMinimizedAttribute as CFString, &minimizedSettable)
            let probeApp = NSRunningApplication(processIdentifier: handle.pid)
            let probePolicyStr: String
            switch probeApp?.activationPolicy {
            case .regular: probePolicyStr = "regular"
            case .accessory: probePolicyStr = "accessory"
            case .prohibited: probePolicyStr = "prohibited"
            default: probePolicyStr = "nil"
            }
            Self.chipProbeLogger.info(
                "minimize-ax-probe app=\(probeApp?.localizedName ?? "(unknown)", privacy: .public) bundleID=\(probeApp?.bundleIdentifier ?? "(none)", privacy: .public) activationPolicy=\(probePolicyStr, privacy: .public) role=\(role ?? "nil", privacy: .public) subrole=\(subrole ?? "nil", privacy: .public) hasMinimizeButton=\(hasMinimizeButton, privacy: .public) currentMinimized=\(String(describing: currentMinimized), privacy: .public) minimizedSettable=\(minimizedSettable.boolValue, privacy: .public)"
            )
        }

        if setMinimized(true, for: handle) {
            let verified = reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element)
            if verified == true {
                return ActionExecution(
                    success: true,
                    mechanism: "set-minimized-attribute",
                    verifiedMinimized: verified
                )
            }
        }

        guard let button = axElementAttribute(kAXMinimizeButtonAttribute as CFString, from: handle.element) else {
            // 버튼 없는 대화상자도 이미 최소화된 상태라면 성공 처리.
            let verified = reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element)
            return ActionExecution(
                success: verified == true,
                mechanism: "missing-minimize-button",
                verifiedMinimized: verified
            )
        }

        guard AXUIElementPerformAction(button, kAXPressAction as CFString) == .success else {
            return ActionExecution(
                success: false,
                mechanism: "press-minimize-button-failed",
                verifiedMinimized: reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element)
            )
        }

        let verified = reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element)
        return ActionExecution(
            success: verified == true,
            mechanism: "press-minimize-button",
            verifiedMinimized: verified
        )
    }

    /// 최소화 해제 후 재조회. 핸들이 유효하지 않을 때는 같은 창을 다시 찾아 한 번 시도.
    func restore(_ handle: WindowHandle) -> ActionExecution {
        if setMinimized(false, for: handle) {
            _ = AXUIElementPerformAction(handle.element, kAXRaiseAction as CFString)
            let verified = reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element)
            return ActionExecution(
                success: verified == false,
                mechanism: "clear-minimized-attribute",
                verifiedMinimized: verified
            )
        }

        guard let rebound = recapture(from: handle) else {
            return ActionExecution(
                success: false,
                mechanism: "recapture-for-restore-failed",
                verifiedMinimized: nil
            )
        }
        guard setMinimized(false, for: rebound) else {
            return ActionExecution(
                success: false,
                mechanism: "clear-minimized-after-recapture-failed",
                verifiedMinimized: reader.boolAttribute(kAXMinimizedAttribute as CFString, from: rebound.element)
            )
        }
        _ = AXUIElementPerformAction(rebound.element, kAXRaiseAction as CFString)
        let verified = reader.boolAttribute(kAXMinimizedAttribute as CFString, from: rebound.element)
        return ActionExecution(
            success: verified == false,
            mechanism: "clear-minimized-after-recapture",
            verifiedMinimized: verified
        )
    }

    func activate(_ handle: WindowHandle) -> Bool {
        activate(handle, requiresFocusedConfirmation: false)
    }

    /// 복원·키 창 지정·전면 전환을 순서대로 처리하고 Finder에서는 대상 창 포커스까지 확인.
    func activate(
        _ handle: WindowHandle,
        requiresFocusedConfirmation: Bool,
        confirmationTimeout: TimeInterval = 0.6,
        pollIntervalMicroseconds: useconds_t = 100_000,
        knownCGWindowID: CGWindowID? = nil,
        knownMinimized: Bool = false,
        preActivateForRestore: Bool = false,
        awaitOnScreenBeforeFocus: Bool = false
    ) -> Bool {
        let runningApp = NSRunningApplication(processIdentifier: handle.pid)
        // 스냅샷의 최소화 값이 참이면 AX 왕복을 생략. 거짓일 때는 오래된 값일 수 있어 현재 상태 확인.
        if knownMinimized || reader.boolAttribute(kAXMinimizedAttribute as CFString, from: handle.element) == true {
            // 최소화되지 않은 다른 창이 없을 때만 앱을 먼저 전면 전환. AppKit이 복원 중인 창을 곧바로 키 창으로 지정.
            if preActivateForRestore, let wid = knownCGWindowID {
                postSkyLightFrontSwitchOnly(pid: handle.pid, windowID: wid)
            }
            guard setMinimized(false, for: handle) else { return false }
            // 최소화 직후 복원 시 40~100ms 동안 화면에서 사라질 수 있으므로 CG 재등장까지 대기. 이때 포커스를 주면 다른 창이 올라옴.
            if awaitOnScreenBeforeFocus, !preActivateForRestore, let wid = knownCGWindowID {
                waitForWindowOnScreen(wid)
            }
            // 복원 요청 직후 스냅샷의 창 ID에 포커스 전달. 중간 AX 조회로 지연되면 기존 전면 앱이 다시 올라올 수 있음.
            if let wid = knownCGWindowID {
                postSkyLightWindowFocus(pid: handle.pid, windowID: wid)
            }
            // 앱 내부의 주 창도 지정해 같은 앱의 다른 창으로 키 입력이 전달되는 상황 방지.
            AXUIElementSetAttributeValue(handle.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }

        // 대상 창에 SkyLight 포커스를 먼저 주고 AXRaise 수행. 연속 전환 시에도 대상 창을 맨 앞으로 이동.
        let focusedViaSkyLight = focusWindowViaSkyLight(pid: handle.pid, element: handle.element)
        let raised = AXUIElementPerformAction(handle.element, kAXRaiseAction as CFString) == .success
        if !focusedViaSkyLight, runningApp?.isActive != true {
            _ = runningApp?.activate(options: [.activateIgnoringOtherApps])
        }

        if requiresFocusedConfirmation {
            return confirmFocused(
                handle,
                timeout: confirmationTimeout,
                pollIntervalMicroseconds: pollIntervalMicroseconds
            )
        }

        return focusedViaSkyLight || raised || runningApp?.isActive == true
    }

    /// 백그라운드에서 화면에 보이는 레이어 0 창인지 2ms마다 확인. 최대 0.9초 후 포커스 시도 계속.
    @discardableResult
    private func waitForWindowOnScreen(_ windowID: CGWindowID, cap: TimeInterval = 0.9) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + cap
        repeat {
            if let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
                let info = list.first,
                (info[kCGWindowIsOnscreen as String] as? Bool) == true,
                (info[kCGWindowLayer as String] as? Int) == 0
            {
                return true
            }
            usleep(2_000)
        } while ProcessInfo.processInfo.systemUptime < deadline
        return false
    }

    /// Finder의 파일 조정 등으로 AX 응답이 100ms 한도를 넘을 수 있어 cannotComplete만 제한 시간 안에서 재시도.
    /// 네트워크 볼륨이 응답하지 않으면 Finder가 약 1초간 다른 AX 요청도 처리하지 못할 수 있음.
    func close(_ handle: WindowHandle) -> Bool {
        let deadline = Date().addingTimeInterval(0.6)
        var attempts = 0
        repeat {
            attempts += 1
            var raw: CFTypeRef?
            let readError = AXUIElementCopyAttributeValue(handle.element, kAXCloseButtonAttribute as CFString, &raw)
            if readError == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
                let pressError = AXUIElementPerformAction(raw as! AXUIElement, kAXPressAction as CFString)
                Self.chipProbeLogger.info(
                    "close-press pid=\(handle.pid, privacy: .public) error=\(pressError.rawValue, privacy: .public) attempt=\(attempts, privacy: .public)"
                )
                if pressError == .success { return true }
                if pressError != .cannotComplete { return false }
            } else if readError != .cannotComplete {
                Self.chipProbeLogger.info(
                    "close-button-read failed pid=\(handle.pid, privacy: .public) error=\(readError.rawValue, privacy: .public)"
                )
                return false
            }
            usleep(50_000)
        } while Date() < deadline
        Self.chipProbeLogger.info(
            "close gave up pid=\(handle.pid, privacy: .public) attempts=\(attempts, privacy: .public)"
        )
        return false
    }

    /// 이전 핸들의 제목과 프레임을 이용해 같은 PID에서 창을 다시 찾음.
    private func recapture(from handle: WindowHandle) -> WindowHandle? {
        captureHandle(
            for: WindowTarget(
                pid: handle.pid,
                title: handle.title,
                bounds: handle.bounds
            )
        )
    }

    /// 포커스 확인에 실패하면 핸들을 다시 찾아 제한 시간까지 대상 요소와 비교.
    private func confirmFocused(
        _ handle: WindowHandle,
        timeout: TimeInterval,
        pollIntervalMicroseconds: useconds_t
    ) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if isFocused(handle) {
                return true
            }
            if let rebound = recapture(from: handle),
                isFocused(rebound)
            {
                return true
            }
            usleep(pollIntervalMicroseconds)
        } while Date() < deadline

        return false
    }

    private func isFocused(_ handle: WindowHandle) -> Bool {
        guard let focusedWindow = reader.focusedWindow(forPID: handle.pid) else {
            return false
        }
        return CFEqual(focusedWindow, handle.element)
    }

    /// 전면 앱의 포커스 창을 최소화하거나 닫을 때 바로 아래의 창을 인계 대상으로 선택.
    /// 화면 기록 권한이 필요한 창 제목은 읽지 않고 CG의 PID·창 ID·레이어와 스냅샷으로 판별.
    func findBackgroundActivationTarget(
        for handle: WindowHandle,
        record: WindowRecord,
        snapshot: DockSnapshot,
        focusedReadBudget: TimeInterval = 0
    ) -> MinimizeHandoffTarget.Verdict {
        // SkyLight 전환 직후 약 1.5초 뒤처질 수 있는 workspace 캐시 대신 실행 앱의 활성 상태 확인.
        guard NSRunningApplication(processIdentifier: handle.pid)?.isActive == true else { return .none }

        let appElement = AXUIElementCreateApplication(handle.pid)
        AXUIElementSetMessagingTimeout(appElement, 0.2)
        // 포커스 읽기가 cannotComplete일 때만 재시도. 포커스 창이 없다는 응답은 그대로 확정.
        let deadline = Date().addingTimeInterval(focusedReadBudget)
        var focused: AXUIElement?
        var readError = AXError.success
        repeat {
            var raw: CFTypeRef?
            readError = AXUIElementCopyAttributeValue(appElement, kAXFocusedWindowAttribute as CFString, &raw)
            if readError == .success, let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() {
                focused = (raw as! AXUIElement)
            }
            guard readError == .cannotComplete, Date() < deadline else { break }
            usleep(20_000)
        } while true
        guard let focused, CFEqual(focused, handle.element) else {
            Self.chipProbeLogger.info(
                "postactivate-target focused-gate failed pid=\(handle.pid, privacy: .public) readError=\(readError.rawValue, privacy: .public)"
            )
            return .none
        }

        let ourPID = pid_t(ProcessInfo.processInfo.processIdentifier)
        guard
            let list = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]]
        else { return .none }

        var zOrder: [MinimizeHandoffTarget.ZOrderedWindow] = []
        for info in list {
            guard let layer = info[kCGWindowLayer as String] as? Int, layer == 0 else { continue }
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t, ownerPID != ourPID else { continue }
            guard let wid = info[kCGWindowNumber as String] as? UInt32 else { continue }
            zOrder.append(.init(pid: ownerPID, cgWindowID: CGWindowID(wid)))
        }

        let verdict = MinimizeHandoffTarget.select(zOrder: zOrder, target: record, snapshot: snapshot)
        switch verdict {
        case .switchTo(let pid, let wid, let windowID):
            Self.chipProbeLogger.info(
                "postactivate-target candidate=\(NSRunningApplication(processIdentifier: pid)?.localizedName ?? "(unknown)", privacy: .public) pid=\(pid, privacy: .public) wid=\(wid, privacy: .public) windowID=\(windowID.rawValue, privacy: .public)"
            )
        case .siblingTakesOver(let windowID):
            Self.chipProbeLogger.info(
                "postactivate-target sibling-takes-over pid=\(handle.pid, privacy: .public) windowID=\(windowID.rawValue, privacy: .public)"
            )
        case .none:
            Self.chipProbeLogger.info("postactivate-target no-eligible-candidate pid=\(handle.pid, privacy: .public)")
        }
        return verdict
    }

    // MARK: - 전면 앱 전환과 대상 창 포커스

    private typealias GetProcessForPIDFunc =
        @convention(c) (pid_t, UnsafeMutablePointer<ProcessSerialNumber>) -> OSStatus

    private static let getProcessForPID: GetProcessForPIDFunc? = {
        let paths = [
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            "/System/Library/Frameworks/CoreServices.framework/CoreServices",
        ]
        for path in paths {
            guard let handle = dlopen(path, RTLD_LAZY) else { continue }
            guard let get = dlsym(handle, "GetProcessForPID") else { continue }
            return unsafeBitCast(get, to: GetProcessForPIDFunc.self)
        }
        return nil
    }()

    /// 다른 창을 올리지 않는 kCPSNoWindows로 인계 앱을 전면 전환한 뒤 원래 앱이 AX에서 비활성이 될 때까지 대기.
    /// NSRunningApplication.isActive는 앱의 이벤트 처리보다 먼저 바뀔 수 있음. 일반 최소화는 최대 100ms 대기.
    func switchFrontmostForHandoff(
        toPID pid: pid_t,
        windowID: CGWindowID,
        awaitingDeactivationOf targetPID: pid_t,
        deactivationCap: TimeInterval = 0.1
    ) -> Bool {
        let route: String
        if postSkyLightFrontSwitchOnly(pid: pid, windowID: windowID, mode: Self.kCPSNoWindows) {
            route = "skylight"
        } else if activateApplicationViaAccessibility(pid: pid) {
            route = "ax-frontmost"
        } else {
            Self.chipProbeLogger.info("switch-frontmost-handoff unavailable pid=\(pid, privacy: .public)")
            return false
        }
        let targetApp = AXUIElementCreateApplication(targetPID)
        AXUIElementSetMessagingTimeout(targetApp, 0.05)
        let deadline = Date().addingTimeInterval(deactivationCap)
        var stillFrontmost: Bool? = true
        var lastAXError: Int32 = 0
        let waitStart = Date()
        repeat {
            var raw: CFTypeRef?
            let axError = AXUIElementCopyAttributeValue(targetApp, kAXFrontmostAttribute as CFString, &raw)
            if axError == .success {
                stillFrontmost = (raw as? NSNumber)?.boolValue
            } else {
                stillFrontmost = nil
                lastAXError = axError.rawValue
            }
            if stillFrontmost == false { break }
            usleep(2_000)
        } while Date() < deadline
        Self.chipProbeLogger.info(
            "switch-frontmost-handoff pid=\(pid, privacy: .public) route=\(route, privacy: .public) targetStillFrontmost=\(String(describing: stillFrontmost), privacy: .public) axError=\(lastAXError, privacy: .public) waitMs=\(Int(Date().timeIntervalSince(waitStart) * 1000), privacy: .public)"
        )
        return true
    }

    /// PSN을 구할 수 없을 때 AXFrontmost로 인계 앱 활성화. 해당 앱의 키 창도 올라올 수 있어 보조 경로로만 사용.
    private func activateApplicationViaAccessibility(pid: pid_t) -> Bool {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        return AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue) == .success
    }

    private typealias SLPSSetFrontWindowFunc =
        @convention(c) (UnsafePointer<ProcessSerialNumber>, UInt32, UInt32) -> Int32
    private typealias SLPSPostEventFunc =
        @convention(c) (UnsafePointer<ProcessSerialNumber>, UnsafePointer<UInt8>) -> Int32

    private static let skyLightFocus: (slps: SLPSSetFrontWindowFunc, post: SLPSPostEventFunc)? = {
        guard let handle = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY),
            let slps = dlsym(handle, "_SLPSSetFrontProcessWithOptions"),
            let post = dlsym(handle, "SLPSPostEventRecordTo")
        else { return nil }
        return (
            unsafeBitCast(slps, to: SLPSSetFrontWindowFunc.self),
            unsafeBitCast(post, to: SLPSPostEventFunc.self)
        )
    }()

    private static let skyLightFocusEnabled =
        DebugSwitch.skylightFocus.isEnabled(in: ProcessInfo.processInfo.environment)

    /// LaunchServices 조회가 일시적으로 실패할 때 같은 PID·시작 시각에 저장한 PSN만 재사용.
    private static let serialNumbers = ProcessGenerationCache<ProcessSerialNumber>()

    private static func processSerialNumber(for pid: pid_t) -> ProcessSerialNumber? {
        guard let getPSN = getProcessForPID else { return nil }
        var psn = ProcessSerialNumber()
        if getPSN(pid, &psn) == noErr {
            serialNumbers.remember(psn, for: pid)
            return psn
        }
        return serialNumbers.value(for: pid)
    }

    /// 복원 전에는 앱만 전환. 키 창 지정 이벤트는 최소화 해제 후 전송.
    fileprivate static let kCPSUserGenerated: UInt32 = 0x200
    /// 최소화 인계 시 해당 앱의 창을 올리지 않는 전면 전환 옵션.
    fileprivate static let kCPSNoWindows: UInt32 = 0x400

    /// 알려진 창 ID와 PSN으로 전면 프로세스만 변경하고 키 창 지정은 보류.
    @discardableResult
    fileprivate func postSkyLightFrontSwitchOnly(
        pid: pid_t,
        windowID: CGWindowID,
        mode: UInt32 = AccessibilityWindowActionExecutor.kCPSUserGenerated
    ) -> Bool {
        guard Self.skyLightFocusEnabled else { return false }
        guard let focus = Self.skyLightFocus, var psn = Self.processSerialNumber(for: pid) else { return false }
        _ = withUnsafePointer(to: &psn) { focus.slps($0, windowID, mode) }
        return true
    }

    /// 알려진 CG 창 ID를 대상으로 AX 왕복 없이 전면 전환과 키 창 지정 이벤트 전송.
    /// macOS 26에서 무시되는 0x0d 쌍 대신 창 지정 mouse-down 한 번 사용. 이후 AXRaise가 연속 전환을 보완.
    /// 컨트롤·크기 조절 영역을 건드리지 않도록 좌표 (300000, 300000) 사용. NaN은 일부 앱에서 원점으로 바뀜.
    /// macOS 14.7.4 이상 인코더가 선언 길이 0xf8 이후를 읽을 수 있어 실제 버퍼는 0x100바이트 확보.
    @discardableResult
    fileprivate func postSkyLightWindowFocus(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard Self.skyLightFocusEnabled else { return false }
        guard Self.skyLightFocus != nil, Self.getProcessForPID != nil else {
            Self.chipProbeLogger.info("skylight-focus unavailable pid=\(pid, privacy: .public)")
            return false
        }
        guard postSkyLightFrontSwitchOnly(pid: pid, windowID: windowID, mode: Self.kCPSUserGenerated) else {
            Self.chipProbeLogger.info("skylight-focus GetProcessForPID failed pid=\(pid, privacy: .public)")
            return false
        }
        return postSkyLightMakeKeyDown(pid: pid, windowID: windowID)
    }

    /// 전면 앱을 변경하지 않고 지정 창에 mouse-down만 전송. 인계 후 새 전면 앱의 키 창 확정.
    @discardableResult
    fileprivate func postSkyLightMakeKeyDown(pid: pid_t, windowID: CGWindowID) -> Bool {
        guard Self.skyLightFocusEnabled else { return false }
        guard let focus = Self.skyLightFocus, var psn = Self.processSerialNumber(for: pid) else { return false }

        var event = [UInt8](repeating: 0, count: 0x100)
        event[0x04] = 0xf8  // 버퍼 크기와 별개인 레코드 선언 길이
        event[0x08] = 0x01  // kCGEventLeftMouseDown만 전송
        event[0x3a] = 0x10  // 호환 구현에서 공통으로 사용하는 값으로 용도 미확인
        var wid = windowID
        withUnsafeBytes(of: &wid) { bytes in
            for index in 0..<4 {
                event[0x3c + index] = bytes[index]
            }
        }
        var offContentPoint = CGPoint(x: 300_000, y: 300_000)
        withUnsafeBytes(of: &offContentPoint) { bytes in
            for index in 0..<16 {
                event[0x20 + index] = bytes[index]
            }
        }
        withUnsafePointer(to: &psn) { pointer in
            event.withUnsafeBufferPointer { _ = focus.post(pointer, $0.baseAddress!) }
        }
        return true
    }

    /// 최소화·닫기가 끝난 뒤 인계 대상 창을 키 창으로 지정.
    func makeKeyAfterHandoff(pid: pid_t, windowID: CGWindowID) {
        postSkyLightMakeKeyDown(pid: pid, windowID: windowID)
    }

    /// 사용자가 보이는 창을 클릭하면 400~900ms 걸릴 수 있는 AX 조회 전에 스냅샷 ID로 포커스 전환.
    /// 최소화 창은 형제 창이 먼저 올라올 수 있어 복원 직후까지 전환 보류.
    @discardableResult
    func focusWindowEarly(pid: pid_t, cgWindowID: CGWindowID) -> Bool {
        postSkyLightWindowFocus(pid: pid, windowID: cgWindowID)
    }

    /// 대상 창에 SkyLight 전환을 시도할 수 있었는지 반환. SkyLight 반환 코드는 보조 경로 전환 조건에서 제외.
    @discardableResult
    func focusWindowViaSkyLight(pid: pid_t, element: AXUIElement) -> Bool {
        guard Self.skyLightFocusEnabled else { return false }
        guard let windowID = reader.cgWindowID(for: element) else {
            Self.chipProbeLogger.info("skylight-focus unavailable pid=\(pid, privacy: .public)")
            return false
        }

        guard postSkyLightWindowFocus(pid: pid, windowID: windowID) else {
            return false
        }
        _ = AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        return true
    }

    private func setMinimized(_ minimized: Bool, for handle: WindowHandle) -> Bool {
        reader.setMinimized(
            minimized,
            for: AXWindowHandle(pid: handle.pid, title: handle.title, bounds: handle.bounds, element: handle.element)
        )
    }

    private func bestMatch(for target: WindowTarget, from elements: [AXUIElement]) -> AXUIElement? {
        let scored = elements.compactMap { element -> (AXUIElement, Int)? in
            let title = axStringAttribute(kAXTitleAttribute as CFString, from: element)
            let bounds = axFrame(of: element)
            let score = AXWindowMatchPolicy.matchScore(
                targetTitle: target.title,
                targetBounds: target.bounds,
                candidateTitle: title,
                candidateBounds: bounds
            )
            return score.map { (element, $0) }
        }

        return scored.min(by: { $0.1 < $1.1 })?.0
    }

    private func normalizedTitle(_ title: String) -> String {
        title
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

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

    init(switches: ActionExecutionSwitches = ActionExecutionSwitches()) {
        self.switches = switches
        windowExecutor = AccessibilityWindowActionExecutor(chipProbeEnabled: switches.chipProbeEnabled)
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
            requiredCGWindowID: request.kind == .closeWindow ? record.cgWindowID : nil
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

            func finishSuccessfulMinimize(_ exec: AccessibilityWindowActionExecutor.ActionExecution) -> Bool {
                finishHandoff(handoff)
                if switches.chipProbeEnabled {
                    Self.chipProbeLogger.info(
                        "minimize-exec-result windowID=\(request.windowID?.rawValue ?? "nil", privacy: .public) success=\(exec.success, privacy: .public) preSwitched=\(preSwitched, privacy: .public) mechanism=\(exec.mechanism, privacy: .public) verifiedMinimized=\(String(describing: exec.verifiedMinimized), privacy: .public)"
                    )
                }
                return true
            }

            let minExec = windowExecutor.minimize(handle)
            if minExec.success {
                return finishSuccessfulMinimize(minExec)
            }
            if justUnhid {
                usleep(100_000)
                if let h = windowExecutor.captureHandle(for: target, attempts: 2, retryIntervalMicroseconds: 100_000) {
                    let retryExec = windowExecutor.minimize(h)
                    if switches.chipProbeEnabled {
                        Self.chipProbeLogger.info(
                            "minimize-exec-result windowID=\(request.windowID?.rawValue ?? "nil", privacy: .public) success=\(retryExec.success, privacy: .public) preSwitched=\(preSwitched, privacy: .public) mechanism=\(retryExec.mechanism, privacy: .public) verifiedMinimized=\(String(describing: retryExec.verifiedMinimized), privacy: .public)"
                        )
                    }
                    return retryExec.success
                }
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
                        return finishSuccessfulMinimize(retryExec)
                    }
                }
            }
            if switches.chipProbeEnabled {
                Self.chipProbeLogger.info(
                    "minimize-exec-result windowID=\(request.windowID?.rawValue ?? "nil", privacy: .public) success=\(minExec.success, privacy: .public) preSwitched=\(preSwitched, privacy: .public) mechanism=\(minExec.mechanism, privacy: .public) verifiedMinimized=\(String(describing: minExec.verifiedMinimized), privacy: .public)"
                )
            }
            return false
        case .closeWindow:
            // 전면 창 닫기에도 최소화와 같은 인계 절차 적용. AppKit이 같은 앱의 다음 창을 먼저 올리는 상황 방지.
            let handoff = beginHandoff(
                handle: handle,
                record: record,
                snapshot: snapshot,
                onHandoffActivePrediction: onHandoffActivePrediction,
                patience: .close
            )
            if windowExecutor.close(handle) {
                finishHandoff(handoff)
                return true
            }
            if justUnhid {
                usleep(100_000)
                if let h = windowExecutor.captureHandle(for: target, attempts: 2, retryIntervalMicroseconds: 100_000) {
                    return windowExecutor.close(h)
                }
            }
            return false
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

private func windows(for pid: pid_t) -> [AXUIElement] {
    let appElement = AXUIElementCreateApplication(pid)
    guard let value = axCopyAttributeValue(kAXWindowsAttribute as CFString, from: appElement),
        let elements = value as? [AXUIElement]
    else {
        return []
    }
    return elements
}

private func axStringAttribute(_ attribute: CFString, from element: AXUIElement) -> String? {
    guard let value = axCopyAttributeValue(attribute, from: element),
        let text = value as? String
    else {
        return nil
    }
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? nil : trimmed
}

private func axBoolAttribute(_ attribute: CFString, from element: AXUIElement) -> Bool? {
    guard let value = axCopyAttributeValue(attribute, from: element),
        let number = value as? NSNumber
    else {
        return nil
    }
    return number.boolValue
}

private func axElementAttribute(_ attribute: CFString, from element: AXUIElement) -> AXUIElement? {
    // 외부 앱이 돌려준 CF 타입을 검증해 잘못된 AX 요소 캐스팅 방지.
    guard let value = axCopyAttributeValue(attribute, from: element),
        CFGetTypeID(value) == AXUIElementGetTypeID()
    else {
        return nil
    }
    return (value as! AXUIElement)
}

private func axFrame(of element: AXUIElement) -> CGRect? {
    guard let positionAX = axCopyAttributeValue(kAXPositionAttribute as CFString, from: element),
        let sizeAX = axCopyAttributeValue(kAXSizeAttribute as CFString, from: element)
    else {
        return nil
    }

    // 위치와 크기를 읽기 전에 반환 객체가 AXValue인지 확인.
    guard CFGetTypeID(positionAX) == AXValueGetTypeID(),
        CFGetTypeID(sizeAX) == AXValueGetTypeID()
    else {
        return nil
    }
    let position = positionAX as! AXValue
    let sizeValueRef = sizeAX as! AXValue

    var point = CGPoint.zero
    var size = CGSize.zero
    guard AXValueGetType(position) == .cgPoint,
        AXValueGetType(sizeValueRef) == .cgSize,
        AXValueGetValue(position, .cgPoint, &point),
        AXValueGetValue(sizeValueRef, .cgSize, &size)
    else {
        return nil
    }

    return CGRect(origin: point, size: size)
}

/// AX 통신 실패(cannotComplete)만 정해진 횟수까지 재시도.
private func axCopyAttributeValue(
    _ attribute: CFString,
    from element: AXUIElement,
    maxAttempts: Int = 2
) -> CFTypeRef? {
    var attempt = 0
    while attempt < maxAttempts {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute, &value)
        if result == .success {
            return value
        }

        if result != .cannotComplete {
            return nil
        }

        attempt += 1
        usleep(20_000)
    }

    return nil
}
