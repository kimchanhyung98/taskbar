import CoreGraphics
import Foundation
import os.lock

enum FullscreenIntentSource: String, Equatable {
    case greenButton
    case keyboardShortcut
}

struct FullscreenIntentSnapshot: Equatable {
    let generation: UInt64
    let pid: pid_t
    let focusedWindowID: CGWindowID
    let buttonFrame: CGRect
    let windowFrame: CGRect
    let screenCGFrame: CGRect
    /// 작업표시줄이 있는 화면의 CG 좌표. 대상 화면에 바가 없으면 숨김 요청 생략.
    /// macOS 15 이전에는 `CGRect`의 Hashable 지원이 없으므로 Set 대신 배열 사용.
    let panelScreenCGFrames: [CGRect]
    let isFullscreen: Bool
    let buttonEnabled: Bool
}

struct FullscreenIntentRequest: Equatable {
    let source: FullscreenIntentSource
    let cacheGeneration: UInt64
    let pid: pid_t
    let focusedWindowID: CGWindowID
    let screenCGFrame: CGRect
}

enum FullscreenIntentDecision {
    static let ansiFKeyCode = CGKeyCode(3)

    private static let intentModifiers: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskSecondaryFn, .maskHelp,
        .maskNumericPad,
    ]

    static func normalizedModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        flags.intersection(intentModifiers)
    }

    /// 현재 바가 있는 화면의 활성 전체 화면 버튼을 보조 키 없이 누른 경우만 요청 생성.
    static func greenButtonRequest(
        location: CGPoint,
        flags: CGEventFlags,
        snapshot: FullscreenIntentSnapshot?
    ) -> FullscreenIntentRequest? {
        guard let snapshot,
            snapshot.buttonEnabled,
            !snapshot.isFullscreen,
            snapshot.panelScreenCGFrames.contains(snapshot.screenCGFrame),
            normalizedModifiers(flags).isEmpty,
            snapshot.buttonFrame.contains(location)
        else {
            return nil
        }
        return request(source: .greenButton, snapshot: snapshot)
    }

    /// Command+Control+F의 첫 입력만 허용하고 반복 입력·다른 보조 키·전체 화면 종료는 제외.
    static func shortcutRequest(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        isRepeat: Bool,
        snapshot: FullscreenIntentSnapshot?
    ) -> FullscreenIntentRequest? {
        guard let snapshot,
            snapshot.buttonEnabled,
            !snapshot.isFullscreen,
            snapshot.panelScreenCGFrames.contains(snapshot.screenCGFrame),
            !isRepeat,
            keyCode == ansiFKeyCode,
            normalizedModifiers(flags) == [.maskCommand, .maskControl]
        else {
            return nil
        }
        return request(source: .keyboardShortcut, snapshot: snapshot)
    }

    static func isEnabled(
        settingEnabled: Bool,
        environment: [String: String]
    ) -> Bool {
        settingEnabled && DebugSwitch.fullscreenIntent.isEnabled(in: environment)
    }

    private static func request(
        source: FullscreenIntentSource,
        snapshot: FullscreenIntentSnapshot
    ) -> FullscreenIntentRequest {
        FullscreenIntentRequest(
            source: source,
            cacheGeneration: snapshot.generation,
            pid: snapshot.pid,
            focusedWindowID: snapshot.focusedWindowID,
            screenCGFrame: snapshot.screenCGFrame
        )
    }
}

enum SpaceSwitchDirection: String, Equatable {
    case left
    case right
}

/// 화면 하나의 Mission Control 공간 순서와 전체 화면 상태를 담은 순수 데이터.
struct SpaceLayoutSnapshot: Equatable {
    /// Mission Control의 왼쪽부터 오른쪽 순서로 정렬한 Space ID.
    let orderedSpaceIDs: [Int]
    /// 전체 화면 Space(`type == 4`)의 ID 집합.
    let fullscreenSpaceIDs: Set<Int>
    let currentSpaceID: Int

    static let fullscreenSpaceType = 4

    /// 일반 데스크톱에서 인접 전체 화면 Space로 이동할 때만 미리 숨김.
    /// 전체 화면에서 데스크톱으로 돌아올 때는 손짓을 예측하지 않고 도착 후 표시 판정에 위임.
    func neighborIsFullscreen(_ direction: SpaceSwitchDirection) -> Bool {
        guard !fullscreenSpaceIDs.contains(currentSpaceID),
            let index = orderedSpaceIDs.firstIndex(of: currentSpaceID)
        else { return false }
        let neighbor = direction == .right ? index + 1 : index - 1
        guard orderedSpaceIDs.indices.contains(neighbor) else { return false }
        return fullscreenSpaceIDs.contains(orderedSpaceIDs[neighbor])
    }

    var hasAnyFullscreenNeighbor: Bool {
        neighborIsFullscreen(.left) || neighborIsFullscreen(.right)
    }
}

/// 화면 UUID별 Space 배치. 손짓은 포인터 화면, 방향키는 후보 화면을 먼저 정한 뒤 판정.
struct SpaceLayoutDirectory: Equatable {
    struct Entry: Equatable {
        let displayUUID: String
        /// 포인터 위치와 비교할 AppKit 전역 좌표.
        let appKitFrame: CGRect
        let layout: SpaceLayoutSnapshot
    }

    let entries: [Entry]

    /// 인접 전체 화면 Space가 있는 화면이 하나라도 있을 때만 이벤트 판정 진행.
    var hasAnyFullscreenNeighbor: Bool {
        entries.contains { $0.layout.hasAnyFullscreenNeighbor }
    }

    func entry(containing point: CGPoint) -> Entry? {
        entries.first { $0.appKitFrame.contains(point) }
    }

    func entry(forDisplayUUID uuid: String) -> Entry? {
        entries.first { $0.displayUUID == uuid }
    }

    /// 지정 방향에 전체 화면 Space가 인접한 화면만 방향키 전환 후보로 반환.
    func displays(withFullscreenNeighbor direction: SpaceSwitchDirection) -> [Entry] {
        entries.filter { $0.layout.neighborIsFullscreen(direction) }
    }

    /// 키보드 대상 화면을 직접 읽을 수 없어 유일 후보, 포인터 화면, 첫 후보 순으로 선택. 후보가 없으면 nil.
    func arrowTarget(_ direction: SpaceSwitchDirection, mouseLocation: CGPoint) -> Entry? {
        let candidates = displays(withFullscreenNeighbor: direction)
        guard !candidates.isEmpty else { return nil }
        if candidates.count == 1 { return candidates[0] }
        return candidates.first { $0.appKitFrame.contains(mouseLocation) } ?? candidates[0]
    }
}

/// 세 손가락 이상에서 수평 이동이 임계값과 수직 이동을 모두 넘을 때 Space 전환 방향 판정.
/// 한 손짓 구간에서는 한 번만 발행하여 반복 숨김 방지.
struct SpaceSwipeTracker: Equatable {
    static let minimumTouches = 3
    static let horizontalThreshold = 0.05
    /// 유효한 터치 표본이 0.4초 동안 없으면 새 손짓으로 처리. 터치 데이터 없는 중간 이벤트는 별도 초기화 금지.
    static let burstGap: TimeInterval = 0.4

    private var anchorX: Double?
    private var anchorY: Double?
    private var lastSampleAt: TimeInterval?
    private var firedInThisBurst = false

    mutating func reset() {
        anchorX = nil
        anchorY = nil
        lastSampleAt = nil
        firedInThisBurst = false
    }

    /// 손짓 이동량을 Space 방향으로 변환. 자연스러운 스크롤은 손가락 이동과 반대 방향, 해제 시 같은 방향.
    mutating func consume(
        touches: Int,
        x: Double,
        y: Double,
        at now: TimeInterval,
        naturalScrolling: Bool
    ) -> SpaceSwitchDirection? {
        if let last = lastSampleAt, now - last > Self.burstGap { reset() }
        guard touches >= Self.minimumTouches else {
            reset()
            return nil
        }
        lastSampleAt = now
        guard let ax = anchorX, let ay = anchorY else {
            anchorX = x
            anchorY = y
            return nil
        }
        guard !firedInThisBurst else { return nil }
        let dx = x - ax
        let dy = y - ay
        guard abs(dx) > Self.horizontalThreshold, abs(dx) > abs(dy) else { return nil }
        firedInThisBurst = true
        let movesRight = naturalScrolling ? (dx < 0) : (dx > 0)
        return movesRight ? .right : .left
    }
}

/// Control+방향키의 Space 전환 의도 판정. 기본 활성화이며 `DOCK_SPACE_INTENT=0`으로 해제.
/// 실제 숨김은 감시자가 인접 전체 화면 Space를 확인한 경우에만 실행.
enum FullscreenSpaceSwitchDecision {
    static let leftArrowKeyCode = CGKeyCode(123)
    static let rightArrowKeyCode = CGKeyCode(124)

    /// 물리 방향키에 기본 포함되는 Fn·숫자 키패드·nonCoalesced 플래그 제외. 사용자 보조 키만 비교.
    private static let userModifiers: CGEventFlags = [
        .maskCommand, .maskControl, .maskAlternate, .maskShift, .maskHelp,
    ]

    static func normalizedModifiers(_ flags: CGEventFlags) -> CGEventFlags {
        flags.intersection(userModifiers)
    }

    static func arrowDirection(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        isRepeat: Bool
    ) -> SpaceSwitchDirection? {
        guard !isRepeat, normalizedModifiers(flags) == [.maskControl] else { return nil }
        switch keyCode {
        case leftArrowKeyCode: return .left
        case rightArrowKeyCode: return .right
        default: return nil
        }
    }

    static func isSpaceSwitchArrow(
        keyCode: CGKeyCode,
        flags: CGEventFlags,
        isRepeat: Bool
    ) -> Bool {
        arrowDirection(keyCode: keyCode, flags: flags, isRepeat: isRepeat) != nil
    }
}

/// 동시에 하나의 조회만 실행하고 진행 중 추가 요청은 후속 조회 한 번으로 병합.
struct FullscreenIntentRefreshCoalescer: Equatable {
    enum Completion: Equatable {
        case ignored
        case idle
        case start(UInt64)
    }

    private(set) var activeToken: UInt64?
    private(set) var needsTrailingRefresh = false
    private var nextToken: UInt64 = 0

    /// 진행 중이면 후속 조회만 표시하고, 유휴 상태이면 새 세대 토큰 발급.
    mutating func request() -> UInt64? {
        guard activeToken == nil else {
            needsTrailingRefresh = true
            return nil
        }
        return begin()
    }

    /// 현재 토큰의 완료만 처리. 정지 전 조회 결과가 새 조회를 끝내지 않도록 구분.
    mutating func complete(token: UInt64) -> Completion {
        guard activeToken == token else { return .ignored }
        if needsTrailingRefresh {
            needsTrailingRefresh = false
            let trailingToken = begin()
            return .start(trailingToken)
        }
        activeToken = nil
        return .idle
    }

    /// 진행 상태만 초기화하고 증가 토큰은 보존하여 이전 완료와 새 조회의 충돌 방지.
    mutating func reset() {
        activeToken = nil
        needsTrailingRefresh = false
    }

    private mutating func begin() -> UInt64 {
        nextToken &+= 1
        activeToken = nextToken
        return nextToken
    }
}

/// 조회 세대·활성 PID·시작 상태가 모두 맞는 결과와 입력 요청만 허용.
enum FullscreenIntentCacheDecision {
    static func shouldApplyRefresh(
        started: Bool,
        expectedObservation: UInt64,
        currentObservation: UInt64,
        expectedCache: UInt64,
        currentCache: UInt64,
        requestedPID: pid_t,
        activePID: pid_t?
    ) -> Bool {
        started
            && expectedObservation == currentObservation
            && expectedCache == currentCache
            && requestedPID == activePID
    }

    static func isCurrentRequest(
        _ request: FullscreenIntentRequest,
        snapshot: FullscreenIntentSnapshot?,
        activePID: pid_t?,
        started: Bool
    ) -> Bool {
        guard started, activePID == request.pid, let snapshot else { return false }
        return snapshot.generation == request.cacheGeneration
            && snapshot.pid == request.pid
            && snapshot.focusedWindowID == request.focusedWindowID
            && snapshot.screenCGFrame == request.screenCGFrame
    }
}

/// 60초 동안 최대 세 번 이벤트 탭 복구. 반복 비활성화 시 재시도를 중단해 입력 지연 방지.
struct FullscreenEventTapRecoveryPolicy: Equatable {
    static let window: TimeInterval = 60
    static let maximumReenables = 3

    private(set) var disableTimes: [TimeInterval] = []
    private(set) var isFused = false

    mutating func recordDisable(_ reason: CGEventType, at now: TimeInterval) -> Bool {
        // 사용자 입력으로 해제된 탭은 이 감시 세션에서 다시 활성화하지 않음.
        if reason == .tapDisabledByUserInput { isFused = true }
        guard !isFused else { return false }
        disableTimes.removeAll { now - $0 > Self.window }
        guard disableTimes.count < Self.maximumReenables else {
            isFused = true
            return false
        }
        disableTimes.append(now)
        return true
    }
}

/// 이벤트 스레드의 시간 초과와 메인 스레드 실행 시작을 하나의 잠금으로 조정.
final class FullscreenIntentHandoffGate {
    enum State: Equatable {
        case pending
        case executing
        case completed
        case cancelled
    }

    private var lock = os_unfair_lock_s()
    private var state: State = .pending

    /// 대기 상태에서만 실행 허용. 이미 시간 초과로 취소된 작업은 무시.
    func beginExecution() -> Bool {
        withLock {
            guard state == .pending else { return false }
            state = .executing
            return true
        }
    }

    func complete() {
        withLock {
            guard state == .executing else { return }
            state = .completed
        }
    }

    /// 아직 시작하지 않은 작업만 취소. 실행 중인 UI 변경은 중간 취소하지 않음.
    @discardableResult
    func cancelIfPending() -> Bool {
        withLock {
            guard state == .pending else { return false }
            state = .cancelled
            return true
        }
    }

    var currentState: State { withLock { state } }

    private func withLock<T>(_ body: () -> T) -> T {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return body()
    }
}
