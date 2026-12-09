import AppKit
import Carbon
import OSLog

/// 작업 카드와 고정 아이콘에서 창 없는 Finder를 열 때 Finder의 새 창 위치 설정 적용.
/// 지원 버전에서는 재열기(aevt/rapp)를 먼저 요청. 실패 시 설정의 폴더 또는 홈 폴더 열기.
/// Finder 시작과 최대 두 번의 이벤트 응답을 기다리므로 메인 스레드에서 호출 금지.
enum FinderNewWindowOpener {
    private static let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "FinderNewWindow")
    private static let finderBundleID = "com.apple.finder"
    private static let reopenTimeout: TimeInterval = 3
    private static let launchTimeout: TimeInterval = 5
    private static let procNotFound = -600
    /// 자동화 동의 창을 띄우지 않는 kAEDoNotPromptForUserConsent 플래그.
    private static let noConsentPrompt: UInt = 0x0002_0000
    private static let directoryProbe = BoundedDirectoryProbe(timeout: 0.5)

    /// 재열기 지원 여부와 Finder 응답에 따라 새 창 요청 방법 선택.
    static func openNewWindow() {
        dispatchPrecondition(condition: .notOnQueue(.main))
        let reopenEnabled = FinderReopenEventGate.isEnabled(
            osMajorVersion: ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
            killSwitchOn: DebugSwitch.finderReopenEvent.isEnabled()
        )
        if reopenEnabled {
            let startedAt = Date()
            var outcome = sendReopenEvent()
            var launched = false
            if outcome == .failed(procNotFound) {
                launched = launchFinder()
                if launched { outcome = sendReopenEvent() }
            }
            logger.info(
                "Finder 새 창 재열기 이벤트 결과=\(String(describing: outcome), privacy: .public) Finder 먼저 실행=\(launched) 소요 시간(ms)=\(Int(Date().timeIntervalSince(startedAt) * 1000))"
            )
            // 시간 초과 뒤에도 Finder가 이벤트를 처리할 수 있어 명시적 실패일 때만 폴더 열기로 전환.
            guard case .failed = outcome else { return }
        }
        openFromPreference()
    }

    /// 종료된 Finder는 재열기 이벤트로 시작되지 않으므로 -600일 때 먼저 실행한 뒤 재전송.
    private static func launchFinder() -> Bool {
        guard let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: finderBundleID) else {
            return false
        }
        let done = DispatchSemaphore(value: 0)
        let result = LaunchResult()
        NSWorkspace.shared.openApplication(at: finderURL, configuration: NSWorkspace.OpenConfiguration()) {
            app,
            error in
            result.succeeded = app != nil && error == nil
            done.signal()
        }
        return done.wait(timeout: .now() + launchTimeout) == .success && result.succeeded
    }

    private final class LaunchResult: @unchecked Sendable {
        var succeeded = false
    }

    /// Finder 번들을 대상으로 응답을 기다리되 사용자 입력과 동의 요청은 차단.
    private static func sendReopenEvent() -> FinderReopenOutcome {
        if let finder = NSRunningApplication.runningApplications(withBundleIdentifier: finderBundleID).first {
            finder.unhide()
            finder.activate(options: [.activateIgnoringOtherApps])
        }
        let event = NSAppleEventDescriptor(
            eventClass: AEEventClass(kCoreEventClass),
            eventID: AEEventID(kAEReopenApplication),
            targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: finderBundleID),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        let options: NSAppleEventDescriptor.SendOptions = [
            .waitForReply, .neverInteract, .init(rawValue: noConsentPrompt),
        ]
        do {
            let reply = try event.sendEvent(options: options, timeout: reopenTimeout)
            let replyError = reply.paramDescriptor(forKeyword: keyErrorNumber).map { Int($0.int32Value) }
            return FinderReopenOutcome.parse(sendError: nil, replyError: replyError)
        } catch {
            return FinderReopenOutcome.parse(sendError: (error as NSError).code, replyError: nil)
        }
    }

    /// 재열기를 쓸 수 없으면 Finder의 설정 경로를 검사하고 접근 가능한 폴더만 열기.
    private static func openFromPreference() {
        let domain = finderBundleID as CFString
        CFPreferencesAppSynchronize(domain)
        let target = CFPreferencesCopyAppValue("NewWindowTarget" as CFString, domain) as? String
        let path = CFPreferencesCopyAppValue("NewWindowTargetPath" as CFString, domain) as? String
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch FinderNewWindowTarget.resolve(target: target, path: path, home: home) {
        case .folder(let url):
            let answer = directoryProbe.check(url)
            logger.info(
                "Finder 새 창 위치 설정=\(target ?? "없음", privacy: .public) 폴더 검사 결과=\(String(describing: answer), privacy: .public)"
            )
            if answer == .directory {
                open(url, fallback: home)
            } else {
                open(home, fallback: nil)
            }
        case .home:
            logger.info("Finder 새 창 위치 설정=\(target ?? "없음", privacy: .public) 대상=홈 폴더")
            open(home, fallback: nil)
        }
    }

    /// Finder에 폴더를 지정해 전달. 명시한 폴더 열기에 실패하면 홈 폴더로 한 번 재시도.
    private static func open(_ url: URL, fallback: URL?) {
        guard let finderURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: finderBundleID) else {
            NSWorkspace.shared.open(url)
            return
        }
        NSWorkspace.shared.open([url], withApplicationAt: finderURL, configuration: NSWorkspace.OpenConfiguration()) {
            _,
            error in
            guard let error else { return }
            logger.error("Finder 새 창 열기 실패 error=\(String(describing: error), privacy: .public)")
            if let fallback { open(fallback, fallback: nil) }
        }
    }
}
