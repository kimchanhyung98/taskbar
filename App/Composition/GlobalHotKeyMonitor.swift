import AppKit
import Carbon.HIToolbox

/// Carbon 등록용 키 코드·수정키와 입력 시점에 확정한 표시 문자열을 함께 보관.
struct GlobalHotKeyShortcut: Equatable {
    let keyCode: UInt32
    let carbonModifiers: UInt32
    /// 메뉴 그룹 제목과 설정 화면에서 공유하는 단축키 표시 문자열.
    let displayGlyphs: String
    let signature: OSType
    let id: UInt32

    var hotKeyID: EventHotKeyID { EventHotKeyID(signature: signature, id: id) }

    /// 기본 Option+Shift+Command+D. 시스템 Dock의 Option+Command+D와 VoiceOver의 Control+Option 회피.
    /// macOS 15의 Option 단독·Option+Shift 문제(FB15168205)는 사용자 단축키 검증에도 동일 적용.
    static let edgeAutoHideMode = GlobalHotKeyShortcut(
        keyCode: UInt32(kVK_ANSI_D),
        carbonModifiers: UInt32(optionKey | shiftKey | cmdKey),
        displayGlyphs: "⌥⇧⌘D",
        signature: 0x5473_4272,  // 'TsBr'
        id: 1
    )

    // 시스템 Dock의 Option+Command+D는 macOS 소유이므로 등록하지 않고 사용자 지정에서도 제외.
}

extension GlobalHotKeyShortcut {
    /// 키 조합을 바꿔도 Carbon 이벤트 식별자는 동일하게 유지.
    init(stored: StoredHotKeyShortcut) {
        self.init(
            keyCode: stored.keyCode,
            carbonModifiers: stored.carbonModifiers,
            displayGlyphs: stored.glyphs,
            signature: Self.edgeAutoHideMode.signature,
            id: Self.edgeAutoHideMode.id
        )
    }

    /// 시작 메뉴는 자동 숨김과 다른 Carbon 식별자로 등록.
    init(startMenu stored: StoredHotKeyShortcut) {
        self.init(
            keyCode: stored.keyCode,
            carbonModifiers: stored.carbonModifiers,
            displayGlyphs: stored.glyphs,
            signature: Self.edgeAutoHideMode.signature,
            id: 2
        )
    }
}

/// Carbon 콜백에서 해석한 눌림·해제 이벤트. 테스트에서는 시스템 이벤트 없이 생성.
enum HotKeyEvent: Equatable {
    case pressed(signature: OSType, id: UInt32)
    case released(signature: OSType, id: UInt32)
}

/// 메인 스레드에서 호출하는 Carbon 등록 경계. onEvent의 true는 이벤트 처리 완료를 의미.
protocol HotKeyBackend: AnyObject {
    func installHandler(onEvent: @escaping (HotKeyEvent) -> Bool) -> OSStatus
    /// 다른 앱이 점유한 조합의 등록 실패를 보장하도록 독점 여부를 명시.
    func register(keyCode: UInt32, modifiers: UInt32, hotKeyID: EventHotKeyID, exclusive: Bool) -> OSStatus
    func unregister()
    func removeHandler()
}

/// 등록한 조합만 받는 Carbon 전역 단축키의 수명 관리. 다른 키 입력은 수집하지 않음.
/// onPressed는 가벼운 상태 변경만 수행하며 동기 AX·CG 수집이나 스냅샷 내보내기는 금지.
@MainActor
final class GlobalHotKeyMonitor {
    enum RegistrationStatus: Equatable {
        case registered
        case handlerInstallFailed(OSStatus)
        case registrationFailed(OSStatus)

        /// 임시 DMG 실행처럼 단축키 모니터가 없는 경우의 등록 실패값.
        static let monitorUnavailable = RegistrationStatus.registrationFailed(OSStatus(paramErr))
    }

    private(set) var shortcut: GlobalHotKeyShortcut
    private let backend: HotKeyBackend
    private let onPressed: () -> Void
    private(set) var isRegistered = false
    /// 키를 놓기 전 반복 pressed 이벤트의 중복 실행 방지.
    private var isPressedDown = false
    /// 등록 성공마다 세대를 변경해 이전 등록에서 예약한 콜백 무효화.
    private var registrationGeneration: UInt64 = 0
    /// 같은 조합의 반복 등록을 막고 이전 인스턴스가 종료되면 점유 충돌만 재시도.
    private var attemptedStatus: RegistrationStatus?

    var hasRegistrationConflict: Bool {
        attemptedStatus == .registrationFailed(OSStatus(eventHotKeyExistsErr))
    }

    init(
        shortcut: GlobalHotKeyShortcut,
        backend: HotKeyBackend = CarbonHotKeyBackend(),
        onPressed: @escaping () -> Void
    ) {
        self.shortcut = shortcut
        self.backend = backend
        self.onPressed = onPressed
    }

    deinit {
        MainActor.assumeIsolated { stop() }
    }

    /// 핸들러 설치 후 단축키를 독점 등록하고 각 실패 단계를 결과로 보존.
    @discardableResult
    func start() -> RegistrationStatus {
        if let attemptedStatus { return attemptedStatus }

        let installStatus = backend.installHandler { [weak self] event in
            self?.handle(event) ?? false
        }
        guard installStatus == noErr else {
            let status = RegistrationStatus.handlerInstallFailed(installStatus)
            attemptedStatus = status
            TaskbarDiagnostics.record(.hotKeyRegistrationFailed)
            return status
        }

        let registerStatus = backend.register(
            keyCode: shortcut.keyCode,
            modifiers: shortcut.carbonModifiers,
            hotKeyID: shortcut.hotKeyID,
            exclusive: true
        )
        guard registerStatus == noErr else {
            // 등록 실패 시 먼저 설치한 핸들러를 제거해 부분 등록 상태를 남기지 않음.
            backend.removeHandler()
            let status = RegistrationStatus.registrationFailed(registerStatus)
            attemptedStatus = status
            TaskbarDiagnostics.record(.hotKeyRegistrationFailed)
            return status
        }

        isRegistered = true
        registrationGeneration &+= 1
        attemptedStatus = .registered
        return .registered
    }

    func stop() {
        // 콜백을 먼저 비활성화하고 눌림 상태를 비운 뒤 등록 자원 해제. 중복 중지 허용.
        let wasRegistered = isRegistered
        isRegistered = false
        isPressedDown = false
        guard wasRegistered else { return }
        backend.unregister()
        backend.removeHandler()
        attemptedStatus = nil
    }

    /// 대기 중 사용자가 바꾼 조합은 보존하고, 단축키를 중단한 상태라면 다음 start까지 등록을 미룸.
    func previousInstancesDidTerminate(for original: GlobalHotKeyShortcut, startImmediately: Bool) {
        guard shortcut == original, hasRegistrationConflict else { return }
        attemptedStatus = nil
        if startImmediately { start() }
    }

    /// 새 단축키 등록에 실패하면 이전 조합으로 복원하고 새 조합의 실패 결과 반환.
    /// 두 등록 시도 모두 실패 캐시를 비우며, 성공 시 세대 변경으로 이전 예약 콜백 제외.
    @discardableResult
    func update(shortcut next: GlobalHotKeyShortcut) -> RegistrationStatus {
        let previous = shortcut
        stop()
        attemptedStatus = nil
        shortcut = next
        let status = start()
        guard status != .registered else { return status }
        stop()
        attemptedStatus = nil
        shortcut = previous
        _ = start()
        return status
    }

    /// 등록 식별자가 맞는 이벤트만 처리하고 눌림·해제 사이의 반복 입력 제거.
    fileprivate func handle(_ event: HotKeyEvent) -> Bool {
        guard isRegistered else { return false }
        switch event {
        case .pressed(let signature, let id):
            guard signature == shortcut.signature, id == shortcut.id else { return false }
            // 키 반복 이벤트는 처리한 것으로 반환하되 동작 콜백은 한 번만 실행.
            guard !isPressedDown else { return true }
            isPressedDown = true
            let queuedGeneration = registrationGeneration
            DispatchQueue.main.async { [weak self] in
                // 예약 당시의 등록 세대가 현재도 유효할 때만 실행.
                guard let self,
                    self.isRegistered,
                    self.registrationGeneration == queuedGeneration
                else { return }
                self.onPressed()
            }
            return true
        case .released(let signature, let id):
            guard signature == shortcut.signature, id == shortcut.id else { return false }
            isPressedDown = false
            return true
        }
    }
}

/// 앱의 메인 실행 루프로 전달되는 Carbon 이벤트의 실제 등록·해제 구현.
final class CarbonHotKeyBackend: HotKeyBackend {
    private var handlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    fileprivate var onEvent: ((HotKeyEvent) -> Bool)?

    func installHandler(onEvent: @escaping (HotKeyEvent) -> Bool) -> OSStatus {
        guard handlerRef == nil else { return OSStatus(paramErr) }
        self.onEvent = onEvent
        var eventTypes = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        var installed: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            carbonHotKeyEventCallback,
            eventTypes.count,
            &eventTypes,
            Unmanaged.passUnretained(self).toOpaque(),
            &installed
        )
        if status == noErr {
            handlerRef = installed
        } else {
            self.onEvent = nil
        }
        return status
    }

    func register(keyCode: UInt32, modifiers: UInt32, hotKeyID: EventHotKeyID, exclusive: Bool) -> OSStatus {
        guard hotKeyRef == nil else { return OSStatus(paramErr) }
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode,
            modifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            exclusive ? OptionBits(kEventHotKeyExclusive) : 0,
            &ref
        )
        if status == noErr { hotKeyRef = ref }
        return status
    }

    func unregister() {
        if let hotKeyRef { UnregisterEventHotKey(hotKeyRef) }
        hotKeyRef = nil
    }

    func removeHandler() {
        if let handlerRef { RemoveEventHandler(handlerRef) }
        handlerRef = nil
        onEvent = nil
    }
}

/// Carbon 이벤트 종류와 식별자를 해석해 backend에 전달.
/// 해석 실패·알 수 없는 종류·미처리 이벤트는 eventNotHandledErr로 시스템에 반환.
private let carbonHotKeyEventCallback: EventHandlerUPP = { _, eventRef, userData in
    guard let eventRef, let userData else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let paramStatus = GetEventParameter(
        eventRef,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard paramStatus == noErr else { return OSStatus(eventNotHandledErr) }

    let event: HotKeyEvent
    switch Int(GetEventKind(eventRef)) {
    case kEventHotKeyPressed:
        event = .pressed(signature: hotKeyID.signature, id: hotKeyID.id)
    case kEventHotKeyReleased:
        event = .released(signature: hotKeyID.signature, id: hotKeyID.id)
    default:
        return OSStatus(eventNotHandledErr)
    }

    let backend = Unmanaged<CarbonHotKeyBackend>.fromOpaque(userData).takeUnretainedValue()
    let handled = backend.onEvent?(event) ?? false
    return handled ? noErr : OSStatus(eventNotHandledErr)
}
