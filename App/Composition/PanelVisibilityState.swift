import ApplicationServices
import CoreGraphics
import Foundation

enum PanelVisibilityReason: Hashable {
    case fullscreen
    case fullscreenTransitionPending
    case edgeAutoHide
}

struct DiagnosticVisibilityChange: Equatable {
    let at: Date
    let unit: String
    let screen: String
    let visible: Bool
    let reasons: [String]
    let source: String
}

struct DiagnosticVisibilityHistory {
    private(set) var changes: [DiagnosticVisibilityChange] = []
    private var visibilityByUnit: [String: Bool] = [:]

    /// 같은 화면 단위의 연속된 동일 상태는 생략하고 실제 전환 이력만 최근 40건 보관.
    @discardableResult
    mutating func noteVisibilityChange(
        unit: String,
        screen: String,
        previousVisible: Bool,
        visible: Bool,
        reasons: Set<PanelVisibilityReason>,
        source: String,
        at: Date = Date()
    ) -> DiagnosticVisibilityChange? {
        let previous = visibilityByUnit[unit] ?? previousVisible
        visibilityByUnit[unit] = visible
        guard previous != visible else { return nil }
        let change = DiagnosticVisibilityChange(
            at: at,
            unit: unit,
            screen: screen,
            visible: visible,
            reasons: Self.reasonNames(reasons),
            source: source
        )
        changes.append(change)
        if changes.count > 40 { changes.removeFirst(changes.count - 40) }
        return change
    }

    mutating func remove(unit: String) { visibilityByUnit.removeValue(forKey: unit) }

    static func reasonNames(_ reasons: Set<PanelVisibilityReason>) -> [String] {
        reasons.map { reason in
            switch reason {
            case .fullscreen: return "fullscreen"
            case .fullscreenTransitionPending: return "fullscreenTransitionPending"
            case .edgeAutoHide: return "edgeAutoHide"
            }
        }.sorted()
    }
}

@MainActor
final class DiagnosticVisibilityRecorder {
    static let shared = DiagnosticVisibilityRecorder()
    var history = DiagnosticVisibilityHistory()
    private var bursts: [String: IssueFullscreenBurst] = [:]
    private let issueLog: IssueLog

    init(issueLog: IssueLog = .shared) { self.issueLog = issueLog }

    func remove(unit: String) {
        history.remove(unit: unit)
        bursts.removeValue(forKey: unit)
    }

    /// 실제 표시 상태가 바뀐 경우에만 해당 패널의 전체 화면 깜박임 횟수를 집계.
    func noteVisibilityChange(
        unit: String,
        screen: String,
        previousVisible: Bool,
        visible: Bool,
        reasons: Set<PanelVisibilityReason>,
        source: String,
        at: Date = Date()
    ) {
        guard
            history.noteVisibilityChange(
                unit: unit,
                screen: screen,
                previousVisible: previousVisible,
                visible: visible,
                reasons: reasons,
                source: source,
                at: at
            ) != nil
        else { return }
        let event = bursts[unit, default: IssueFullscreenBurst()].change(
            visible: visible,
            fullscreenReason: reasons.contains(.fullscreen) || reasons.contains(.fullscreenTransitionPending),
            at: at
        )
        issueLog.record(event, bundleID: TaskbarIdentity.bundleID, at: at)
    }
}

struct FullscreenPanelDisplayTracker {
    private var number: UInt32?
    private var frame: CGRect?

    /// 화면 번호나 Quartz 프레임이 바뀌면 이전 전체 화면 조회를 다시 수행할 대상으로 구분.
    mutating func move(to number: UInt32?, frame: CGRect?) -> Bool {
        guard self.number != number || self.frame != frame else { return false }
        self.number = number
        self.frame = frame
        return true
    }
}

enum FullscreenSpaceHoldDisposition: Equatable {
    case apply
    case hold
    case stale
}

enum FullscreenSpaceHoldDecision {
    static let postSpaceConfirmationDelay: TimeInterval = 0.12
    static let activationFallbackDelay: TimeInterval = 0.5

    static func shouldBegin(isFullscreen: Bool, hasInputIntent: Bool) -> Bool {
        isFullscreen && !hasInputIntent
    }

    /// 대기 세대와 다른 응답은 폐기하고 같은 세대의 최종 확인만 패널에 적용.
    static func disposition(
        isFullscreenVerdict: Bool,
        expectedGeneration: UInt64?,
        activeGeneration: UInt64?,
        isFinalWindowedConfirmation: Bool
    ) -> FullscreenSpaceHoldDisposition {
        guard let activeGeneration else {
            return expectedGeneration == nil ? .apply : .stale
        }
        guard expectedGeneration == activeGeneration else { return .stale }
        // 유예 시간에는 중간 판정을 보류하고 최종 CG·AX 판정만 적용.
        // 전체 화면 종료 직후 CG에 남은 이전 값이 AX 확인 요청을 취소하는 현상을 방지.
        if isFinalWindowedConfirmation { return .apply }
        return .hold
    }
}

/// AXFullScreen 표시 없이 화면을 덮은 창은 CG로 해당 창만 감시.
/// 활성 앱이 바뀌지 않아도 창이 사라지거나 화면을 덮지 않게 되면 5초 주기 확인에 앞서 AX로 재판정.
enum OverlayWindowWatch {
    static let tickInterval: TimeInterval = 0.25

    /// 조회 결과가 nil이면 창이 사라진 상태. 화면 밖이거나 더는 화면을 덮지 않을 때에도 재확인.
    static func shouldRecheck(isOnscreen: Bool?, bounds: CGRect?, screenCGFrame: CGRect) -> Bool {
        guard let isOnscreen, isOnscreen, let bounds else { return true }
        let t = FullscreenWindowClassifier.frameTolerance
        return abs(bounds.width - screenCGFrame.width) >= t
            || abs(bounds.height - screenCGFrame.height) >= t
            || abs(bounds.minX - screenCGFrame.minX) >= t
            || abs(bounds.minY - screenCGFrame.minY) >= t
    }
}

/// 전체 화면 Space가 사라질 때 숨겨진 패널이 일반 데스크톱의 일부에서 빠질 수 있음.
/// 창의 collectionBehavior를 한 실행 루프 동안 바꿨다가 복구하고, 소속을 다시 읽어 필요한 경우 재시도.
enum AllSpacesMembership {
    static let maxRepairAttempts = 3
    /// WindowServer가 소속 변경을 반영한 뒤 확인하기 위한 대기 시간.
    static let verifyDelay: TimeInterval = 0.12

    /// 일반 데스크톱 중 창이 빠진 Space 목록. 일반 데스크톱이 하나뿐이면 복구 대상이 없음.
    static func missingSpaceIDs(windowSpaceIDs: [Int], desktopSpaceIDs: [Int]) -> [Int] {
        guard desktopSpaceIDs.count > 1 else { return [] }
        let owned = Set(windowSpaceIDs)
        return desktopSpaceIDs.filter { !owned.contains($0) }.sorted()
    }

    static func shouldRetry(attempt: Int) -> Bool { attempt < maxRepairAttempts }
}

enum EdgeAutoHideInhibitor: Hashable {
    case dragging
    case startMenu
    case windowPreview
    /// 작업표시줄이나 상태 메뉴를 조작하는 동안 자동 숨김을 보류.
    case taskbarMenuOpen
    /// 높이 조절 중 포인터가 패널을 벗어나도 드래그한 바만 표시 유지.
    /// 다른 화면에도 억제를 걸면 그곳의 숨은 바까지 깨어남.
    case interactiveResize
    case interactiveLabelWidth
}

struct PanelVisibilityState: Equatable {
    var hideReasons: Set<PanelVisibilityReason> = []
    var autoHideInhibitors: Set<EdgeAutoHideInhibitor> = []
    private(set) var fullscreenTransitionGeneration: UInt64?

    var isVisible: Bool { hideReasons.isEmpty }
    var isHiddenForFullscreen: Bool {
        hideReasons.contains(.fullscreen) || hideReasons.contains(.fullscreenTransitionPending)
    }

    mutating func setFullscreen(_ active: Bool) {
        setReason(.fullscreen, active: active)
    }

    /// 입력 예측 단계에서는 전체 화면 확정과 별도의 사유로 패널을 숨김.
    mutating func beginFullscreenTransition(generation: UInt64) {
        fullscreenTransitionGeneration = generation
        hideReasons.insert(.fullscreenTransitionPending)
    }

    /// 같은 세대의 예측 숨김을 확정 숨김으로 전환.
    @discardableResult
    mutating func confirmFullscreenTransition(generation: UInt64) -> Bool {
        guard fullscreenTransitionGeneration == generation else { return false }
        fullscreenTransitionGeneration = nil
        hideReasons.remove(.fullscreenTransitionPending)
        hideReasons.insert(.fullscreen)
        return true
    }

    /// 만료된 세대의 예측 숨김만 해제하고 다른 숨김 사유는 유지.
    @discardableResult
    mutating func timeoutFullscreenTransition(generation: UInt64) -> Bool {
        guard fullscreenTransitionGeneration == generation else { return false }
        fullscreenTransitionGeneration = nil
        hideReasons.remove(.fullscreenTransitionPending)
        return true
    }

    mutating func setEdgeAutoHidden(_ active: Bool) {
        setReason(.edgeAutoHide, active: active)
    }

    mutating func setInhibitor(_ inhibitor: EdgeAutoHideInhibitor, active: Bool) {
        if active {
            autoHideInhibitors.insert(inhibitor)
        } else {
            autoHideInhibitors.remove(inhibitor)
        }
    }

    /// 자동 숨김 설정을 끄거나 조작 중이면 가장자리 숨김만 해제.
    mutating func reconcileEdgeAutoHide(isEnabled: Bool) {
        if !isEnabled || !autoHideInhibitors.isEmpty {
            hideReasons.remove(.edgeAutoHide)
        }
    }

    private mutating func setReason(_ reason: PanelVisibilityReason, active: Bool) {
        if active {
            hideReasons.insert(reason)
        } else {
            hideReasons.remove(reason)
        }
    }
}

@MainActor
enum EdgeAutoHideRuntimeRules {
    static let fixedIdleHideDelay: Double = 0.2

    /// 같은 화면에서 이미 예약한 깨우기는 하단을 벗어나도 되는 화면 이동 요청만 교체 가능.
    static func shouldScheduleWake(
        onPanelScreen: Bool,
        existingRequiresHotZone: Bool?,
        requiresHotZone: Bool
    ) -> Bool {
        guard onPanelScreen else { return false }
        guard let existingRequiresHotZone else { return true }
        // 화면 전환 후 작업표시줄이 나타나는 동안 포인터가 가장자리를 벗어날 수 있다.
        return existingRequiresHotZone && !requiresHotZone
    }

    /// 자동 숨김 상태에서 다른 숨김 이유·조작 억제가 없고 깨우기 지연이 유한할 때만 허용.
    static func canArmWake(state: PanelVisibilityState, delay: Double) -> Bool {
        state.hideReasons.contains(.edgeAutoHide)
            && !state.hideReasons.contains(.fullscreen)
            && !state.hideReasons.contains(.fullscreenTransitionPending)
            && state.autoHideInhibitors.isEmpty
            && delay != AppSettingsStore.neverHideDelay
            && delay < AppSettingsStore.neverWakeDelay
    }

    /// 자동 숨김·전체 화면·전환 사유나 조작 억제 조건이 있으면 유휴 숨김 타이머를 예약하지 않음.
    static func canArmIdleHide(state: PanelVisibilityState, delay: Double) -> Bool {
        !state.hideReasons.contains(.edgeAutoHide)
            && !state.hideReasons.contains(.fullscreen)
            && !state.hideReasons.contains(.fullscreenTransitionPending)
            && state.autoHideInhibitors.isEmpty
            && delay != AppSettingsStore.neverHideDelay
    }

    /// 깨우기 지연의 길이와 관계없이 이탈 후 숨김은 고정 지연 사용.
    static func idleHideInterval(for delay: Double) -> Double? {
        guard delay > AppSettingsStore.neverHideDelay else { return nil }
        return fixedIdleHideDelay
    }

    /// 하단 가장자리에서 깨우기와 자동 숨김이 반복되지 않도록 유한한 깨우기 지연을 설정한 동안만 숨김을 보류.
    static func bottomHotZoneSuppressesIdleHide(delay: Double) -> Bool {
        delay != AppSettingsStore.neverHideDelay && delay < AppSettingsStore.neverWakeDelay
    }
}
