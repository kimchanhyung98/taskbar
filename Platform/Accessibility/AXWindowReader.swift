import AppKit
import ApplicationServices
import CoreGraphics
import Darwin
import Foundation

enum AXWindowTitleRead: Equatable {
    case value(String)
    case empty
    case unread(AXError)

    var title: String? {
        if case .value(let title) = self { return title }
        return nil
    }

    /// 제목을 읽지 못했을 때만 이전 제목 유지. 빈 제목은 그대로 반영.
    func resolvedTitle(previousTitle: String? = nil) -> String {
        switch self {
        case .value(let title): return title
        case .empty: return ""
        case .unread: return previousTitle ?? ""
        }
    }

    /// 속성 미지원과 값 없음은 빈 제목으로, 통신 오류와 타입 불일치는 읽기 실패로 구분.
    static func classify(result: AXError, value: CFTypeRef?) -> Self {
        switch result {
        case .success:
            guard let text = value as? String else { return .unread(.failure) }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .empty : .value(trimmed)
        case .attributeUnsupported, .noValue:
            return .empty
        default:
            return .unread(result)
        }
    }
}

struct AXWindowSnapshot {
    let pid: Int32
    let cgWindowID: UInt32?
    let titleRead: AXWindowTitleRead
    let bounds: CGRect?
    let role: String?
    let subrole: String?
    let isMinimized: Bool
    let isFocusedWindow: Bool
    let element: AXUIElement

    let isMinimizedRead: Bool?

    var title: String? { titleRead.title }

    init(
        pid: Int32,
        cgWindowID: UInt32?,
        titleRead: AXWindowTitleRead,
        bounds: CGRect?,
        role: String?,
        subrole: String?,
        isMinimized: Bool,
        isFocusedWindow: Bool,
        element: AXUIElement,
        isMinimizedRead: Bool? = nil
    ) {
        self.pid = pid
        self.cgWindowID = cgWindowID
        self.titleRead = titleRead
        self.bounds = bounds
        self.role = role
        self.subrole = subrole
        self.isMinimized = isMinimized
        self.isFocusedWindow = isFocusedWindow
        self.element = element
        self.isMinimizedRead = isMinimizedRead
    }
}

struct AXWindowTarget {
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

struct AXWindowHandle {
    let pid: Int32
    let title: String?
    let bounds: CGRect?
    let element: AXUIElement
}

enum AXWindowFrameAttribute: Equatable {
    case position
    case size
}

enum AXWindowAttributeSettableStatus: Equatable {
    case settable
    case notSettable
    case unread(AXError)

    var isSettable: Bool {
        if case .settable = self { return true }
        return false
    }
}

struct AXWindowFrameSettableStatus: Equatable {
    let position: AXWindowAttributeSettableStatus
    let size: AXWindowAttributeSettableStatus

    var canSetSize: Bool { size.isSettable }
    var canSetFrame: Bool { position.isSettable && size.isSettable }
}

enum AXWindowFrameWriteFailure: Error, Equatable {
    case invalidGeometry
    case initialFrameUnavailable
    case initialFrameMismatch(expected: CGRect, actual: CGRect)
    case capabilityQueryFailed(attribute: AXWindowFrameAttribute, error: AXError)
    case attributeNotSettable(AXWindowFrameAttribute)
    case valueCreationFailed(AXWindowFrameAttribute)
    case writeCancelled
    case writeFailed(attribute: AXWindowFrameAttribute, error: AXError)
    case verificationUnavailable
    case verificationMismatch(expected: CGRect, actual: CGRect)

    fileprivate var mayHaveMutatedWindow: Bool {
        switch self {
        case .writeFailed, .verificationUnavailable, .verificationMismatch:
            return true
        case .invalidGeometry,
            .initialFrameUnavailable,
            .initialFrameMismatch,
            .capabilityQueryFailed,
            .attributeNotSettable,
            .valueCreationFailed,
            .writeCancelled:
            return false
        }
    }
}

enum AXWindowFrameRollbackResult: Equatable {
    case notRequested
    case restored(actualFrame: CGRect)
    case failed(reason: AXWindowFrameWriteFailure, actualFrame: CGRect?)
}

enum AXWindowFrameWriteResult: Equatable {
    case success(actualFrame: CGRect)
    case failure(reason: AXWindowFrameWriteFailure, rollback: AXWindowFrameRollbackResult)
}

enum AXWindowReadResult {
    case success([AXWindowSnapshot])
    case unread(AXError)

    var windowsOrEmpty: [AXWindowSnapshot] {
        switch self {
        case .success(let windows): return windows
        case .unread: return []
        }
    }

    var isSuccess: Bool {
        if case .success = self { return true }
        return false
    }
}

protocol AppTrackerWindowReading: Sendable {
    func windows(forPID pid: pid_t) -> [AXWindowSnapshot]
    func windowReadResult(forPID pid: pid_t) -> AXWindowReadResult
    func inventoryWindows(forPID pid: pid_t, messagingTimeout: TimeInterval) -> AXWindowReadResult
}

struct AXWindowReader: AppTrackerWindowReading, Sendable {
    func windows(for app: NSRunningApplication) -> [AXWindowSnapshot] {
        windows(forPID: app.processIdentifier)
    }

    func windows(forPID pid: pid_t) -> [AXWindowSnapshot] {
        windowReadResult(forPID: pid).windowsOrEmpty
    }

    /// 시스템 기본 AX 시간 제한(약 6초)으로 최대 두 번 조회하는 호환 경로. 메인 스레드에서 호출 금지.
    /// 진단용으로 실패 원인을 보존. 이벤트·정기 조사는 제한 시간을 지정하는 inventoryWindows 사용.
    func windowReadResult(forPID pid: pid_t) -> AXWindowReadResult {
        readWindows(forPID: pid, messagingTimeout: nil)
    }

    func inventoryWindows(for app: NSRunningApplication, messagingTimeout: TimeInterval) -> AXWindowReadResult {
        readWindows(forPID: app.processIdentifier, messagingTimeout: messagingTimeout)
    }

    /// 호출자가 지정한 AX 메시지 제한 시간을 적용해 백그라운드에서 현재 창 목록 조사.
    func inventoryWindows(forPID pid: pid_t, messagingTimeout: TimeInterval) -> AXWindowReadResult {
        readWindows(forPID: pid, messagingTimeout: messagingTimeout)
    }

    /// 창 목록을 못 읽은 경우와 창이 없는 경우를 구분하고, 개별 속성 오류는 해당 창에만 반영.
    private func readWindows(forPID pid: pid_t, messagingTimeout: TimeInterval?) -> AXWindowReadResult {
        let appElement = AXUIElementCreateApplication(pid)
        applyMessagingTimeout(messagingTimeout, to: appElement)

        var rawWindows: CFTypeRef?
        let maxAttempts = messagingTimeout == nil ? 2 : 1
        let result = copyAttributeValue(
            kAXWindowsAttribute as CFString,
            from: appElement,
            into: &rawWindows,
            maxAttempts: maxAttempts
        )
        guard result == .success, let elements = rawWindows as? [AXUIElement] else {
            return .unread(result)
        }

        let focusedElement = elementAttribute(kAXFocusedWindowAttribute as CFString, from: appElement)
        return .success(
            elements.map { element in
                applyMessagingTimeout(messagingTimeout, to: element)
                let minimized = boolAttribute(
                    kAXMinimizedAttribute as CFString,
                    from: element,
                    maxAttempts: maxAttempts
                )
                return AXWindowSnapshot(
                    pid: pid,
                    cgWindowID: cgWindowID(for: element, maxAttempts: maxAttempts),
                    titleRead: titleAttribute(from: element, maxAttempts: maxAttempts),
                    bounds: frame(of: element, maxAttempts: maxAttempts),
                    role: stringAttribute(kAXRoleAttribute as CFString, from: element, maxAttempts: maxAttempts),
                    subrole: stringAttribute(kAXSubroleAttribute as CFString, from: element, maxAttempts: maxAttempts),
                    isMinimized: minimized ?? false,
                    isFocusedWindow: focusedElement.map { CFEqual($0, element) } ?? false,
                    element: element,
                    isMinimizedRead: minimized
                )
            }
        )
    }

    /// 제목·프레임이 일치하는 단일 후보 선택. 숨김 해제 직후처럼 AX가 늦게 나타나는 경우만 설정된 횟수만큼 재시도.
    func captureHandle(
        for target: AXWindowTarget,
        attempts: Int = 1,
        retryIntervalMicroseconds: useconds_t = 0,
        messagingTimeout: TimeInterval? = nil
    ) -> AXWindowHandle? {
        guard AXIsProcessTrusted() else { return nil }
        let boundedAttempts = max(1, attempts)

        for attempt in 0..<boundedAttempts {
            let candidates: [AXWindowSnapshot]
            if let timeout = messagingTimeout {
                switch inventoryWindows(forPID: target.pid, messagingTimeout: timeout) {
                case .success(let s): candidates = s
                case .unread: candidates = []
                }
            } else {
                candidates = windows(forPID: target.pid)
            }
            if let snapshot = bestMatch(for: target, from: candidates) {
                return AXWindowHandle(
                    pid: target.pid,
                    title: snapshot.title,
                    bounds: snapshot.bounds,
                    element: snapshot.element
                )
            }

            if attempt < boundedAttempts - 1, retryIntervalMicroseconds > 0 {
                usleep(retryIntervalMicroseconds)
            }
        }

        return nil
    }

    /// 포커스 창, 주 창, 전체 창 순서로 CG 창 ID 대조. 모든 조회가 한 시간 예산을 공유.
    func captureHandle(
        forPID pid: pid_t,
        cgWindowID: CGWindowID,
        messagingTimeout: TimeInterval = 0.1
    ) -> AXWindowHandle? {
        guard AXIsProcessTrusted(),
            cgWindowID != 0,
            messagingTimeout.isFinite,
            messagingTimeout > 0
        else {
            return nil
        }

        let deadline = ProcessInfo.processInfo.systemUptime + messagingTimeout
        let appElement = AXUIElementCreateApplication(pid)

        func remainingTimeout() -> TimeInterval? {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            return remaining > 0 ? remaining : nil
        }

        func matches(_ element: AXUIElement) -> Bool {
            guard let timeout = remainingTimeout() else { return false }
            applyMessagingTimeout(timeout, to: element)
            if let bridgedID = AXWindowIDBridge.cgWindowID(for: element) {
                return bridgedID == cgWindowID
            }

            for attribute in AXWindowIDBridge.fallbackAttributeNames {
                guard let timeout = remainingTimeout() else { return false }
                applyMessagingTimeout(timeout, to: element)
                if numericWindowIDAttribute(attribute, from: element, maxAttempts: 1) == cgWindowID {
                    return true
                }
            }
            return false
        }

        func elementAttributeWithinDeadline(_ attribute: CFString) -> AXUIElement? {
            guard let timeout = remainingTimeout() else { return nil }
            applyMessagingTimeout(timeout, to: appElement)
            return elementAttribute(attribute, from: appElement, maxAttempts: 1)
        }

        if let focused = elementAttributeWithinDeadline(kAXFocusedWindowAttribute as CFString),
            matches(focused)
        {
            return AXWindowHandle(pid: pid, title: nil, bounds: nil, element: focused)
        }
        if let main = elementAttributeWithinDeadline(kAXMainWindowAttribute as CFString),
            matches(main)
        {
            return AXWindowHandle(pid: pid, title: nil, bounds: nil, element: main)
        }

        guard let timeout = remainingTimeout() else { return nil }
        applyMessagingTimeout(timeout, to: appElement)
        var rawWindows: CFTypeRef?
        guard
            copyAttributeValue(
                kAXWindowsAttribute as CFString,
                from: appElement,
                into: &rawWindows,
                maxAttempts: 1
            ) == .success,
            let elements = rawWindows as? [AXUIElement],
            let element = elements.first(where: matches)
        else {
            return nil
        }

        return AXWindowHandle(
            pid: pid,
            title: nil,
            bounds: nil,
            element: element
        )
    }

    func focusedWindow(forPID pid: pid_t) -> AXUIElement? {
        elementAttribute(kAXFocusedWindowAttribute as CFString, from: AXUIElementCreateApplication(pid))
    }

    func stringAttribute(_ attribute: CFString, from element: AXUIElement, maxAttempts: Int = 2) -> String? {
        guard let value = copyAttributeValue(attribute, from: element, maxAttempts: maxAttempts),
            let text = value as? String
        else {
            return nil
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    func titleAttribute(from element: AXUIElement, maxAttempts: Int = 2) -> AXWindowTitleRead {
        var value: CFTypeRef?
        let result = copyAttributeValue(
            kAXTitleAttribute as CFString,
            from: element,
            into: &value,
            maxAttempts: maxAttempts
        )
        return AXWindowTitleRead.classify(result: result, value: value)
    }

    func boolAttribute(_ attribute: CFString, from element: AXUIElement, maxAttempts: Int = 2) -> Bool? {
        guard let value = copyAttributeValue(attribute, from: element, maxAttempts: maxAttempts),
            let number = value as? NSNumber
        else {
            return nil
        }
        return number.boolValue
    }

    static func cgWindowID(for element: AXUIElement) -> CGWindowID? {
        AXWindowIDBridge.cgWindowID(for: element)
    }

    /// 시스템 브리지에서 창 번호를 얻지 못하면 앱이 노출한 AXWindowID·AXWindowNumber 확인.
    func cgWindowID(for element: AXUIElement, maxAttempts: Int = 2) -> UInt32? {
        if let bridgedID = AXWindowIDBridge.cgWindowID(for: element) {
            return bridgedID
        }

        for attribute in AXWindowIDBridge.fallbackAttributeNames {
            if let id = numericWindowIDAttribute(attribute, from: element, maxAttempts: maxAttempts) {
                return id
            }
        }

        return nil
    }

    /// 캐시의 창 ID 검증. 불일치는 폐기 근거이며 조회 실패(nil)는 다음 탐색으로 넘어갈 근거.
    func matchesCGWindowID(
        _ expected: CGWindowID,
        element: AXUIElement,
        messagingTimeout: TimeInterval
    ) -> Bool? {
        applyMessagingTimeout(messagingTimeout, to: element)
        guard let actual = AXWindowIDBridge.cgWindowID(for: element) else { return nil }
        return actual == expected
    }

    /// 외부 앱이 반환한 CF 타입을 확인한 뒤에만 AX 요소로 변환.
    func elementAttribute(
        _ attribute: CFString,
        from element: AXUIElement,
        maxAttempts: Int = 2
    ) -> AXUIElement? {
        guard let value = copyAttributeValue(attribute, from: element, maxAttempts: maxAttempts),
            CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeBitCast(value, to: AXUIElement.self)
    }

    func frame(of element: AXUIElement, maxAttempts: Int = 2) -> CGRect? {
        guard
            let positionAX = copyAttributeValue(
                kAXPositionAttribute as CFString,
                from: element,
                maxAttempts: maxAttempts
            ),
            let sizeAX = copyAttributeValue(kAXSizeAttribute as CFString, from: element, maxAttempts: maxAttempts)
        else {
            return nil
        }

        guard let position = axValue(from: positionAX),
            let sizeValueRef = axValue(from: sizeAX)
        else {
            return nil
        }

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

    func frame(of element: AXUIElement, messagingTimeout: TimeInterval) -> CGRect? {
        applyMessagingTimeout(messagingTimeout, to: element)
        return frame(of: element, maxAttempts: 1)
    }

    /// 위치와 크기를 각각 쓸 수 있는지 조회해 속성 미지원과 통신 오류를 구분.
    func frameSettableStatus(
        of element: AXUIElement,
        messagingTimeout: TimeInterval = 0.1
    ) -> AXWindowFrameSettableStatus {
        applyMessagingTimeout(messagingTimeout, to: element)
        return AXWindowFrameSettableStatus(
            position: settableStatus(kAXPositionAttribute as CFString, on: element),
            size: settableStatus(kAXSizeAttribute as CFString, on: element)
        )
    }

    /// 크기 변경 후 위치까지 검증. 쓰기가 창을 변경했을 가능성이 있을 때만 지정한 프레임으로 복구 시도.
    func setSize(
        _ size: CGSize,
        for element: AXUIElement,
        messagingTimeout: TimeInterval = 0.1,
        verificationTolerance: CGFloat = 1,
        onlyIfCurrentMatches expectedCurrentFrame: CGRect? = nil,
        restoreOnFailureTo restoreFrame: CGRect? = nil,
        preWriteCheck: () -> Bool = { true }
    ) -> AXWindowFrameWriteResult {
        applyMessagingTimeout(messagingTimeout, to: element)
        guard isValid(size: size), isValid(tolerance: verificationTolerance),
            expectedCurrentFrame.map(isValid(frame:)) ?? true,
            restoreFrame.map(isValid(frame:)) ?? true
        else {
            return .failure(reason: .invalidGeometry, rollback: .notRequested)
        }

        switch writeSize(
            size,
            to: element,
            verificationTolerance: verificationTolerance,
            onlyIfCurrentMatches: expectedCurrentFrame,
            preWriteCheck: preWriteCheck
        ) {
        case let .success(actualFrame):
            return .success(actualFrame: actualFrame)
        case let .failure(reason):
            return .failure(
                reason: reason,
                rollback: rollbackResult(
                    after: reason,
                    to: restoreFrame,
                    for: element,
                    verificationTolerance: verificationTolerance
                )
            )
        }
    }

    /// 프레임 변경 전 기하 값과 허용 오차 검증. 쓰기 실패와 복구 결과를 함께 반환.
    func setFrame(
        _ frame: CGRect,
        for element: AXUIElement,
        messagingTimeout: TimeInterval = 0.1,
        verificationTolerance: CGFloat = 1,
        onlyIfCurrentMatches expectedCurrentFrame: CGRect? = nil,
        restoreOnFailureTo restoreFrame: CGRect? = nil
    ) -> AXWindowFrameWriteResult {
        applyMessagingTimeout(messagingTimeout, to: element)
        guard isValid(frame: frame), isValid(tolerance: verificationTolerance),
            expectedCurrentFrame.map(isValid(frame:)) ?? true,
            restoreFrame.map(isValid(frame:)) ?? true
        else {
            return .failure(reason: .invalidGeometry, rollback: .notRequested)
        }

        switch writeFrame(
            frame,
            to: element,
            verificationTolerance: verificationTolerance,
            onlyIfCurrentMatches: expectedCurrentFrame
        ) {
        case let .success(actualFrame):
            return .success(actualFrame: actualFrame)
        case let .failure(reason):
            return .failure(
                reason: reason,
                rollback: rollbackResult(
                    after: reason,
                    to: restoreFrame,
                    for: element,
                    verificationTolerance: verificationTolerance
                )
            )
        }
    }

    func setMinimized(_ minimized: Bool, for handle: AXWindowHandle) -> Bool {
        let value: CFTypeRef = minimized ? kCFBooleanTrue : kCFBooleanFalse
        let result = AXUIElementSetAttributeValue(
            handle.element,
            kAXMinimizedAttribute as CFString,
            value
        )
        return result == .success
    }

    func copyAttributeValue(
        _ attribute: CFString,
        from element: AXUIElement,
        maxAttempts: Int = 2
    ) -> CFTypeRef? {
        var value: CFTypeRef?
        let result = copyAttributeValue(attribute, from: element, into: &value, maxAttempts: maxAttempts)
        return result == .success ? value : nil
    }

    /// 대상 앱이 일시적으로 응답하지 않을 때만 남은 횟수 안에서 재시도.
    @discardableResult
    func copyAttributeValue(
        _ attribute: CFString,
        from element: AXUIElement,
        into value: inout CFTypeRef?,
        maxAttempts: Int = 2
    ) -> AXError {
        var attempt = 0
        var lastResult: AXError = .failure
        while attempt < maxAttempts {
            let result = AXUIElementCopyAttributeValue(element, attribute, &value)
            if result == .success {
                return result
            }

            lastResult = result
            if result != .cannotComplete {
                return result
            }

            attempt += 1
        }

        return lastResult
    }

    private func numericWindowIDAttribute(
        _ attribute: CFString,
        from element: AXUIElement,
        maxAttempts: Int
    ) -> UInt32? {
        guard let value = copyAttributeValue(attribute, from: element, maxAttempts: maxAttempts) else {
            return nil
        }
        return AXWindowIDBridge.cgWindowID(from: value)
    }

    private func axValue(from value: CFTypeRef) -> AXValue? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return unsafeBitCast(value, to: AXValue.self)
    }

    private func settableStatus(
        _ attribute: CFString,
        on element: AXUIElement
    ) -> AXWindowAttributeSettableStatus {
        var isSettable = DarwinBoolean(false)
        let result = AXUIElementIsAttributeSettable(element, attribute, &isSettable)
        guard result == .success else { return .unread(result) }
        return isSettable.boolValue ? .settable : .notSettable
    }

    /// 현재 프레임과 요청값이 허용 오차 안이면 쓰기 생략. 변경 시 AX 쓰기 전후에 실제 프레임 확인.
    private func writeSize(
        _ size: CGSize,
        to element: AXUIElement,
        verificationTolerance: CGFloat,
        onlyIfCurrentMatches expectedCurrentFrame: CGRect? = nil,
        preWriteCheck: () -> Bool
    ) -> Result<CGRect, AXWindowFrameWriteFailure> {
        guard let initialFrame = frame(of: element, maxAttempts: 1) else {
            return .failure(.initialFrameUnavailable)
        }
        if let expectedCurrentFrame,
            !framesMatch(initialFrame, expectedCurrentFrame, tolerance: verificationTolerance)
        {
            return .failure(.initialFrameMismatch(expected: expectedCurrentFrame, actual: initialFrame))
        }

        let expectedFrame = CGRect(origin: initialFrame.origin, size: size)
        if framesMatch(initialFrame, expectedFrame, tolerance: verificationTolerance) {
            return .success(initialFrame)
        }

        switch settableStatus(kAXSizeAttribute as CFString, on: element) {
        case .settable:
            break
        case .notSettable:
            return .failure(.attributeNotSettable(.size))
        case let .unread(error):
            return .failure(.capabilityQueryFailed(attribute: .size, error: error))
        }

        var mutableSize = size
        guard let sizeValue = AXValueCreate(.cgSize, &mutableSize) else {
            return .failure(.valueCreationFailed(.size))
        }
        if let expectedCurrentFrame {
            guard let currentFrame = frame(of: element, maxAttempts: 1) else {
                return .failure(.initialFrameUnavailable)
            }
            guard framesMatch(currentFrame, expectedCurrentFrame, tolerance: verificationTolerance) else {
                return .failure(.initialFrameMismatch(expected: expectedCurrentFrame, actual: currentFrame))
            }
        }

        guard preWriteCheck() else { return .failure(.writeCancelled) }
        let writeResult = AXUIElementSetAttributeValue(
            element,
            kAXSizeAttribute as CFString,
            sizeValue
        )
        guard writeResult == .success else {
            return .failure(.writeFailed(attribute: .size, error: writeResult))
        }

        guard let actualFrame = frame(of: element, maxAttempts: 1) else {
            return .failure(.verificationUnavailable)
        }
        guard framesMatch(actualFrame, expectedFrame, tolerance: verificationTolerance) else {
            return .failure(.verificationMismatch(expected: expectedFrame, actual: actualFrame))
        }
        return .success(actualFrame)
    }

    /// 크기·위치 중 필요한 속성만 쓰되, 필요한 속성 모두를 변경할 수 있는지 먼저 확인.
    private func writeFrame(
        _ targetFrame: CGRect,
        to element: AXUIElement,
        verificationTolerance: CGFloat,
        onlyIfCurrentMatches expectedCurrentFrame: CGRect? = nil
    ) -> Result<CGRect, AXWindowFrameWriteFailure> {
        guard let initialFrame = frame(of: element, maxAttempts: 1) else {
            return .failure(.initialFrameUnavailable)
        }
        if let expectedCurrentFrame,
            !framesMatch(initialFrame, expectedCurrentFrame, tolerance: verificationTolerance)
        {
            return .failure(.initialFrameMismatch(expected: expectedCurrentFrame, actual: initialFrame))
        }
        if framesMatch(initialFrame, targetFrame, tolerance: verificationTolerance) {
            return .success(initialFrame)
        }

        let needsSize = !sizesMatch(
            initialFrame.size,
            targetFrame.size,
            tolerance: verificationTolerance
        )
        let needsPosition = !pointsMatch(
            initialFrame.origin,
            targetFrame.origin,
            tolerance: verificationTolerance
        )

        if needsSize {
            switch settableStatus(kAXSizeAttribute as CFString, on: element) {
            case .settable:
                break
            case .notSettable:
                return .failure(.attributeNotSettable(.size))
            case let .unread(error):
                return .failure(.capabilityQueryFailed(attribute: .size, error: error))
            }
        }
        if needsPosition {
            switch settableStatus(kAXPositionAttribute as CFString, on: element) {
            case .settable:
                break
            case .notSettable:
                return .failure(.attributeNotSettable(.position))
            case let .unread(error):
                return .failure(.capabilityQueryFailed(attribute: .position, error: error))
            }
        }

        var mutableSize = targetFrame.size
        let sizeValue = needsSize ? AXValueCreate(.cgSize, &mutableSize) : nil
        if needsSize, sizeValue == nil {
            return .failure(.valueCreationFailed(.size))
        }

        var mutablePosition = targetFrame.origin
        let positionValue = needsPosition ? AXValueCreate(.cgPoint, &mutablePosition) : nil
        if needsPosition, positionValue == nil {
            return .failure(.valueCreationFailed(.position))
        }
        if let expectedCurrentFrame {
            guard let currentFrame = frame(of: element, maxAttempts: 1) else {
                return .failure(.initialFrameUnavailable)
            }
            guard framesMatch(currentFrame, expectedCurrentFrame, tolerance: verificationTolerance) else {
                return .failure(.initialFrameMismatch(expected: expectedCurrentFrame, actual: currentFrame))
            }
        }

        if let sizeValue {
            let result = AXUIElementSetAttributeValue(
                element,
                kAXSizeAttribute as CFString,
                sizeValue
            )
            guard result == .success else {
                return .failure(.writeFailed(attribute: .size, error: result))
            }
        }

        if let positionValue {
            let result = AXUIElementSetAttributeValue(
                element,
                kAXPositionAttribute as CFString,
                positionValue
            )
            guard result == .success else {
                return .failure(.writeFailed(attribute: .position, error: result))
            }
        }

        guard let actualFrame = frame(of: element, maxAttempts: 1) else {
            return .failure(.verificationUnavailable)
        }
        guard framesMatch(actualFrame, targetFrame, tolerance: verificationTolerance) else {
            return .failure(.verificationMismatch(expected: targetFrame, actual: actualFrame))
        }
        return .success(actualFrame)
    }

    /// 변경 시도 전의 실패에는 롤백 생략. 복구 실패 시 마지막으로 읽은 프레임을 함께 제공.
    private func rollbackResult(
        after failure: AXWindowFrameWriteFailure,
        to restoreFrame: CGRect?,
        for element: AXUIElement,
        verificationTolerance: CGFloat
    ) -> AXWindowFrameRollbackResult {
        guard failure.mayHaveMutatedWindow, let restoreFrame else {
            return .notRequested
        }

        switch writeFrame(
            restoreFrame,
            to: element,
            verificationTolerance: verificationTolerance
        ) {
        case let .success(actualFrame):
            return .restored(actualFrame: actualFrame)
        case let .failure(reason):
            return .failed(
                reason: reason,
                actualFrame: frame(of: element, maxAttempts: 1)
            )
        }
    }

    private func isValid(size: CGSize) -> Bool {
        size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0
    }

    private func isValid(frame: CGRect) -> Bool {
        frame.origin.x.isFinite
            && frame.origin.y.isFinite
            && isValid(size: frame.size)
    }

    private func isValid(tolerance: CGFloat) -> Bool {
        tolerance.isFinite && tolerance >= 0
    }

    private func framesMatch(_ lhs: CGRect, _ rhs: CGRect, tolerance: CGFloat) -> Bool {
        pointsMatch(lhs.origin, rhs.origin, tolerance: tolerance)
            && sizesMatch(lhs.size, rhs.size, tolerance: tolerance)
    }

    private func pointsMatch(_ lhs: CGPoint, _ rhs: CGPoint, tolerance: CGFloat) -> Bool {
        abs(lhs.x - rhs.x) <= tolerance && abs(lhs.y - rhs.y) <= tolerance
    }

    private func sizesMatch(_ lhs: CGSize, _ rhs: CGSize, tolerance: CGFloat) -> Bool {
        abs(lhs.width - rhs.width) <= tolerance && abs(lhs.height - rhs.height) <= tolerance
    }

    private func applyMessagingTimeout(_ timeout: TimeInterval?, to element: AXUIElement) {
        guard let timeout else { return }
        _ = AXUIElementSetMessagingTimeout(element, Float(timeout))
    }

    /// 제목·프레임으로 후보가 하나로 좁혀질 때만 창 핸들 채택.
    private func bestMatch(
        for target: AXWindowTarget,
        from snapshots: [AXWindowSnapshot]
    ) -> AXWindowSnapshot? {
        let candidates = snapshots.map {
            AXWindowMatchPolicy.Candidate(title: $0.title, bounds: $0.bounds, cgWindowID: $0.cgWindowID)
        }
        guard
            let index = AXWindowMatchPolicy.uniqueBestMatchIndex(
                targetTitle: target.title,
                targetBounds: target.bounds,
                requiredCGWindowID: target.requiredCGWindowID,
                candidates: candidates
            )
        else { return nil }
        return snapshots[index]
    }

}

private enum AXWindowIDBridge {
    typealias GetWindowFunction = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError

    static let fallbackAttributeNames: [CFString] = [
        "AXWindowID" as CFString,
        "AXWindowNumber" as CFString,
    ]

    private static let getWindowFunction: GetWindowFunction? = {
        let frameworkPaths = [
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            "/System/Library/Frameworks/ApplicationServices.framework/Frameworks/HIServices.framework/HIServices",
        ]
        let symbolNames = [
            "_AXUIElementGetWindow",
            "AXUIElementGetWindow",
        ]

        for path in frameworkPaths {
            guard let handle = dlopen(path, RTLD_LAZY) else { continue }
            for symbolName in symbolNames {
                if let symbol = dlsym(handle, symbolName) {
                    return unsafeBitCast(symbol, to: GetWindowFunction.self)
                }
            }
        }

        return nil
    }()

    static func cgWindowID(for element: AXUIElement) -> UInt32? {
        guard let getWindowFunction else { return nil }

        var windowID = CGWindowID(0)
        guard getWindowFunction(element, &windowID) == .success else {
            return nil
        }
        return windowID == 0 ? nil : UInt32(windowID)
    }

    /// 숫자 또는 십진 문자열로 전달된 창 번호 해석. 0은 창 ID로 사용하지 않음.
    static func cgWindowID(from value: CFTypeRef) -> UInt32? {
        if let number = value as? NSNumber {
            let id = number.uint32Value
            return id == 0 ? nil : id
        }

        if let string = value as? String,
            let id = UInt32(string.trimmingCharacters(in: .whitespacesAndNewlines))
        {
            return id == 0 ? nil : id
        }

        return nil
    }
}
