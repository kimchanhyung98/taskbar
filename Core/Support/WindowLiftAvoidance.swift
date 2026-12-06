import CoreGraphics
import Darwin
import Foundation

struct WindowLiftAvoidanceContext: Equatable {
    /// 창의 목표 프레임을 계산할 AppKit 전역 좌표.
    let geometry: WindowLiftAvoidance.Geometry
    /// 앞쪽 창부터 검사할 때 사용하는 CG 전역 좌표.
    let screenCGFrame: CGRect
    let visibleCGFrame: CGRect
    /// 왼쪽 위가 원점인 CG·AX 좌표와 왼쪽 아래가 원점인 AppKit 좌표를 변환할 때 쓰는 주 화면 높이.
    let primaryScreenHeight: CGFloat
}

/// 작업표시줄과 겹치는 창의 크기·감시 주기·세션 전이를 결정. 기하 계산은 AppKit 전역 좌표를 사용.
enum WindowLiftAvoidance {
    static let detectionTolerance: CGFloat = 12
    static let verificationTolerance: CGFloat = 2
    static let clearance: CGFloat = 2
    static let animationDuration: TimeInterval = 0.5
    /// 사용자가 최대화를 해제할 때의 보간 시간. 프레임별 AX 왕복 시간만큼 실제 소요 시간 증가 가능.
    static let userRestoreAnimationDuration: TimeInterval = 0.25
    static let animationFramesPerSecond: Double = 30
    static let globalDetectionInterval: TimeInterval = 0.2
    static let trackedSessionProbeInterval: TimeInterval = 0.05
    static let maximumReliftCount = 1
    /// 앱이 약 450ms 안에 원래 크기를 다시 적용하는 경우를 고려해 1초 안의 복귀를 앱의 응답으로 분류. 포기한 세션의 재시작에도 같은 기준 적용.
    static let appReassertWindow: TimeInterval = 1.0
    /// 창 관리자가 반복해서 최대화를 되돌리면 두 회차에서 중단. 외부 프레임이 관찰되거나 창이 사라지면 기록 해제.
    static let maximumStandoffRounds = 2
    /// 하단 분할 창의 최소 크기를 사용 가능 영역의 비율로 지정. 시스템의 반쪽·모서리 분할과 3·4열 배치를 허용.
    static let tileMinimumWidthFraction: CGFloat = 0.25
    static let tileMinimumHeightFraction: CGFloat = 0.30

    enum PollCadence {
        static let idleInterval: TimeInterval = 1.0

        /// 관리할 창·복원 작업이 있을 때는 0.2초, 유휴 상태에서는 1초 간격으로 검사.
        static func interval(
            hasSessions: Bool,
            hasSuppressedFrames: Bool,
            isRestoring: Bool
        ) -> TimeInterval {
            hasSessions || hasSuppressedFrames || isRestoring
                ? globalDetectionInterval
                : idleInterval
        }
    }

    struct EventPollCoalescer: Equatable {
        enum Action: Equatable {
            case none
            case start
            case schedule(after: TimeInterval)
        }

        private(set) var pending = false
        private(set) var lastStartedAt: TimeInterval?

        mutating func request(at now: TimeInterval, scanInFlight: Bool) -> Action {
            pending = true
            return drain(at: now, scanInFlight: scanInFlight)
        }

        mutating func scanCompleted(at now: TimeInterval) -> Action {
            guard pending else { return .none }
            return drain(at: now, scanInFlight: false)
        }

        mutating func cooldownFired(at now: TimeInterval, scanInFlight: Bool) -> Action {
            guard pending else { return .none }
            return drain(at: now, scanInFlight: scanInFlight)
        }

        mutating func reset() {
            pending = false
            lastStartedAt = nil
        }

        /// 스캔 중 들어온 요청을 보존하고 최근 탐색과의 최소 간격이 지나면 한 번만 실행.
        private mutating func drain(at now: TimeInterval, scanInFlight: Bool) -> Action {
            guard !scanInFlight else { return .none }
            if let lastStartedAt {
                let remaining = globalDetectionInterval - (now - lastStartedAt)
                if remaining > 0.000_001 { return .schedule(after: remaining) }
            }
            pending = false
            lastStartedAt = now
            return .start
        }
    }

    /// CG 창 ID는 해당 창이 살아 있는 동안만 유효하므로 전체 CG 목록에서 사라진 키는 정리.
    struct WindowKey: Hashable {
        let pid: pid_t
        let cgWindowID: CGWindowID
    }

    struct Modes: Equatable {
        let maximized: Bool
        let tiles: Bool
        let general: Bool
    }

    enum Kind: Equatable {
        case maximized, tile, general
    }

    struct Geometry: Equatable {
        /// 왼쪽 아래를 원점으로 하는 AppKit 전역 좌표.
        let screenFrame: CGRect
        let visibleFrame: CGRect
        let taskbarTop: CGFloat
        var taskbarHorizontalRange: ClosedRange<CGFloat>? = nil

        func fillsVisibleFrame(
            _ frame: CGRect,
            tolerance: CGFloat = WindowLiftAvoidance.detectionTolerance
        ) -> Bool {
            guard mostlyBelongsToScreen(frame) else { return false }
            return WindowLiftAvoidance.fillsVisibleFrame(
                frame,
                visible: visibleFrame,
                tolerance: tolerance
            )
        }

        /// 하단과 다른 한 변이 사용 가능 영역에 맞닿고 창 전체가 그 안에 있는 분할 창 감지. 8pt 타일 여백은 허용 오차에 포함하고 모서리의 작은 창은 최소 크기로 제외.
        func isBottomDockedTile(
            _ frame: CGRect,
            tolerance: CGFloat = WindowLiftAvoidance.detectionTolerance
        ) -> Bool {
            guard mostlyBelongsToScreen(frame),
                WindowLiftAvoidance.isValid(frame: visibleFrame),
                tolerance.isFinite,
                tolerance >= 0
            else {
                return false
            }
            let visible = visibleFrame
            guard abs(frame.minY - visible.minY) <= tolerance,
                frame.minX >= visible.minX - tolerance,
                frame.maxX <= visible.maxX + tolerance,
                frame.maxY <= visible.maxY + tolerance,
                frame.width >= visible.width * WindowLiftAvoidance.tileMinimumWidthFraction - tolerance,
                frame.height >= visible.height * WindowLiftAvoidance.tileMinimumHeightFraction
            else {
                return false
            }
            return abs(frame.maxY - visible.maxY) <= tolerance
                || abs(frame.minX - visible.minX) <= tolerance
                || abs(frame.maxX - visible.maxX) <= tolerance
        }

        /// 최대화·분할·일반 창을 차례로 분류해 비활성화한 종류가 일반 창으로 다시 선택되는 경우 방지.
        func liftKind(for frame: CGRect, modes: Modes) -> Kind? {
            if fillsVisibleFrame(frame) { return modes.maximized ? .maximized : nil }
            if isBottomDockedTile(frame) { return modes.tiles ? .tile : nil }
            guard modes.general, mostlyBelongsToScreen(frame),
                WindowLiftAvoidance.isValid(frame: visibleFrame), taskbarTop.isFinite,
                taskbarTop > screenFrame.minY, frame.minY < taskbarTop,
                frame.maxY > max(visibleFrame.minY, taskbarTop + WindowLiftAvoidance.clearance)
                    + WindowLiftAvoidance.verificationTolerance
            else { return nil }
            if let range = taskbarHorizontalRange,
                frame.maxX <= range.lowerBound || frame.minX >= range.upperBound
            {
                return nil
            }
            return .general
        }

        func isLiftEligible(_ frame: CGRect, modes: Modes) -> Bool {
            liftKind(for: frame, modes: modes) != nil
        }

        /// 조정 대상 창의 위쪽·왼쪽과 너비를 유지하고 아래쪽만 올린 목표 프레임 계산.
        func liftTargetFrame(
            for frame: CGRect,
            modes: Modes,
            clearance: CGFloat = WindowLiftAvoidance.clearance
        ) -> CGRect? {
            guard isLiftEligible(frame, modes: modes),
                clearance.isFinite,
                clearance >= 0,
                taskbarTop.isFinite
            else {
                return nil
            }
            return WindowLiftAvoidance.adjustedFrame(
                for: frame,
                targetBottom: max(frame.minY, visibleFrame.minY, taskbarTop + clearance)
            )
        }

        /// 사용자 조작으로 새 분할·일반 창 배치가 생기면 조정 재개. 최대화 창이 다시 최대화된 경우에는 원래 프레임과의 일치를 요구.
        func suppressionReleasesOnNewFrame(
            _ frame: CGRect,
            suppressedNative: CGRect,
            userEra: Bool,
            modes: Modes
        ) -> Bool {
            guard userEra, modes.tiles || modes.general, let kind = liftKind(for: frame, modes: modes) else {
                return false
            }
            return kind != .maximized || !fillsVisibleFrame(suppressedNative)
        }

        /// 창의 위쪽·왼쪽과 너비를 유지하고 아래쪽을 시스템 예약 영역과 작업표시줄 위에 배치.
        func adjustedFrame(
            for maximizedFrame: CGRect,
            clearance: CGFloat = WindowLiftAvoidance.clearance
        ) -> CGRect? {
            guard fillsVisibleFrame(maximizedFrame),
                clearance.isFinite,
                clearance >= 0,
                taskbarTop.isFinite
            else {
                return nil
            }

            let targetBottom = max(
                maximizedFrame.minY,
                visibleFrame.minY,
                taskbarTop + clearance
            )
            return WindowLiftAvoidance.adjustedFrame(
                for: maximizedFrame,
                targetBottom: targetBottom
            )
        }

        /// 창 면적의 절반 이상이 이 화면에 걸쳐 있을 때만 해당 화면에서 조정.
        private func mostlyBelongsToScreen(_ frame: CGRect) -> Bool {
            guard WindowLiftAvoidance.isValid(frame: frame),
                WindowLiftAvoidance.isValid(frame: screenFrame)
            else {
                return false
            }
            let overlap = frame.intersection(screenFrame)
            guard !overlap.isNull, !overlap.isEmpty else { return false }
            return overlap.width * overlap.height >= frame.width * frame.height * 0.5
        }
    }

    /// 창의 네 가장자리가 사용 가능 영역과 허용 오차 안에서 일치하는지 확인.
    static func fillsVisibleFrame(
        _ frame: CGRect,
        visible: CGRect,
        tolerance: CGFloat = detectionTolerance
    ) -> Bool {
        guard isValid(frame: frame),
            isValid(frame: visible),
            tolerance.isFinite,
            tolerance >= 0
        else {
            return false
        }
        return abs(frame.minX - visible.minX) <= tolerance
            && abs(frame.maxX - visible.maxX) <= tolerance
            && abs(frame.minY - visible.minY) <= tolerance
            && abs(frame.maxY - visible.maxY) <= tolerance
    }

    /// 최대화 여부를 이미 판정한 호출 경로에서 하단 여백을 반영한 프레임 계산.
    static func adjustedFrame(
        for frame: CGRect,
        taskbarTopY: CGFloat,
        clearance: CGFloat = clearance
    ) -> CGRect? {
        guard taskbarTopY.isFinite,
            clearance.isFinite,
            clearance >= 0
        else {
            return nil
        }
        return adjustedFrame(
            for: frame,
            targetBottom: max(frame.minY, taskbarTopY + clearance)
        )
    }

    static func framesMatch(
        _ lhs: CGRect,
        _ rhs: CGRect,
        tolerance: CGFloat = verificationTolerance
    ) -> Bool {
        guard isValid(frame: lhs),
            isValid(frame: rhs),
            tolerance.isFinite,
            tolerance >= 0
        else {
            return false
        }
        return abs(lhs.minX - rhs.minX) <= tolerance
            && abs(lhs.minY - rhs.minY) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    enum FrameClassification: Equatable {
        case target
        case native
        case managedTrajectory
        case external
    }

    /// 허용 오차로 범위가 겹쳐도 목표·원래·조정 경로·외부 프레임 순서로 판정.
    static func frameClassification(
        of frame: CGRect,
        nativeFrame: CGRect,
        targetFrame: CGRect,
        tolerance: CGFloat = verificationTolerance
    ) -> FrameClassification {
        guard isValid(frame: frame),
            isValid(frame: nativeFrame),
            isValid(frame: targetFrame),
            tolerance.isFinite,
            tolerance >= 0
        else {
            return .external
        }
        if framesMatch(frame, targetFrame, tolerance: tolerance) { return .target }
        if framesMatch(frame, nativeFrame, tolerance: tolerance) { return .native }

        let lowerBottom = min(nativeFrame.minY, targetFrame.minY)
        let upperBottom = max(nativeFrame.minY, targetFrame.minY)
        let followsFixedEdges =
            abs(frame.minX - nativeFrame.minX) <= tolerance
            && abs(frame.width - nativeFrame.width) <= tolerance
            && abs(frame.maxY - nativeFrame.maxY) <= tolerance
        if followsFixedEdges,
            frame.minY >= lowerBottom,
            frame.minY <= upperBottom
        {
            return .managedTrajectory
        }
        return .external
    }

    /// AX 쓰기 전 0·100·250ms 검증에서 두 관찰값의 오차 확인.
    static func samplesAreStable(
        _ sample: CGRect,
        comparedTo reference: CGRect,
        tolerance: CGFloat = verificationTolerance
    ) -> Bool {
        framesMatch(sample, reference, tolerance: tolerance)
    }

    /// 첫 CG 프레임, 재조회한 CG 프레임, AX 프레임을 쌍마다 비교해 허용 오차가 누적되는 경우 제외.
    static func samplesAreStable(
        initialCGFrame: CGRect,
        confirmedCGFrame: CGRect,
        confirmedAXFrame: CGRect,
        tolerance: CGFloat = verificationTolerance
    ) -> Bool {
        framesMatch(initialCGFrame, confirmedCGFrame, tolerance: tolerance)
            && framesMatch(initialCGFrame, confirmedAXFrame, tolerance: tolerance)
            && framesMatch(confirmedCGFrame, confirmedAXFrame, tolerance: tolerance)
    }

    // MARK: - AX 상태 동기화 재시도 주기

    struct PollSchedule: Equatable {
        /// CG 감지 시점부터의 절대 기한. 0이면 첫 AX 조회를 즉시 시작.
        let deadlines: [TimeInterval]

        static let standard = PollSchedule(deadlines: [0, 0.1, 0.25])

        var incrementalDelays: [TimeInterval] {
            var previous: TimeInterval = 0
            return deadlines.map { deadline in
                defer { previous = deadline }
                return max(0, deadline - previous)
            }
        }

        func remainingDelay(for index: Int, elapsed: TimeInterval) -> TimeInterval? {
            guard deadlines.indices.contains(index), elapsed.isFinite else { return nil }
            return max(0, deadlines[index] - max(0, elapsed))
        }
    }

    // MARK: - 창 위치 조정 상태

    struct WriteAttempt: Equatable {
        /// 비동기 AX 쓰기 결과는 시작 시 부여한 세대와 일치할 때만 반영.
        let generation: UInt64
        /// 쓰기 중에 처리한 가장 최근 CG 관찰 세대.
        let latestObservationGeneration: UInt64
        let nativeFrame: CGRect
        let targetFrame: CGRect
        /// 이 최대화 세션에서 앱이 되돌린 프레임에 대응해 재조정한 횟수.
        let reliftCount: Int
        /// 포기 후 재시작한 누적 회차. 외부 프레임으로 세션이 끝나면 초기화.
        let standoffRounds: Int

        var isRelift: Bool { reliftCount > 0 }
    }

    struct LiftedSession: Equatable {
        /// 이 창에서 받아들인 최신 관찰 세대. 창의 생존 기간과 별개로 갱신.
        let generation: UInt64
        let nativeFrame: CGRect
        /// 실제 적용값에 생기는 ±2pt 오차가 다음 회차 목표에 누적되지 않도록 요청한 프레임 보존.
        let adjustedFrame: CGRect
        let reliftCount: Int
        /// 조정 완료 시각. 원래 크기가 돌아올 때까지 걸린 시간으로 앱의 응답과 사용자 조작 구분.
        let settledAt: TimeInterval
        let standoffRounds: Int
    }

    enum AbandonReason: Equatable {
        case reliftLimitReached
        case writeFailed
    }

    struct AbandonedSession: Equatable {
        let generation: UInt64
        let nativeFrame: CGRect
        let adjustedFrame: CGRect
        let reliftCount: Int
        let reason: AbandonReason
        /// 포기 상태에 들어간 시각. 이후 관찰에서도 보존해 재시작 기한이 밀리지 않게 함.
        let abandonedAt: TimeInterval
        let standoffRounds: Int
    }

    enum SessionState: Equatable {
        case idle
        case writing(WriteAttempt)
        case lifted(LiftedSession)
        case abandoned(AbandonedSession)
    }

    /// 모든 이벤트 시각은 systemUptime 기준. 상태 전이는 이벤트로 전달된 시간만 사용.
    enum Event: Equatable {
        case maximizedDetected(generation: UInt64, at: TimeInterval, nativeFrame: CGRect, targetFrame: CGRect)
        case writeFinished(generation: UInt64, at: TimeInterval, actualFrame: CGRect, reliftCount: Int)
        case writeFailed(generation: UInt64, at: TimeInterval, reliftCount: Int)
        case reliftLimitReached(generation: UInt64, at: TimeInterval, reliftCount: Int)
        /// 살아 있는 창이 사용 가능 영역을 채우지 않게 되었을 때 전달하는 관찰값.
        case nonMaximizedObserved(generation: UInt64, at: TimeInterval, frame: CGRect)
        case windowUnavailable(generation: UInt64)
        /// 앱이 잠시 다른 프레임을 거쳐 제한 시간 안에 원래 크기로 돌아온 경우. 이전 회차를 이어받아 매번 새 재시도 기회가 생기는 현상 방지.
        case detourReturnObserved(
            generation: UInt64,
            at: TimeInterval,
            nativeFrame: CGRect,
            targetFrame: CGRect,
            standoffRounds: Int
        )
    }

    enum Action: Equatable {
        case none
        case write(targetFrame: CGRect, rollbackFrame: CGRect, generation: UInt64, isRelift: Bool)
        case abandon(AbandonReason)
        case clear
    }

    struct Transition: Equatable {
        let state: SessionState
        let action: Action
    }

    /// 첫 최대화 후 앱이 즉시 원래 크기를 적용하면 한 번만 재조정. 시간 경계 밖의 최대화는 다시 시작하되 포기 후 재시도에는 회차 한도 적용.
    static func reduce(state: SessionState, event: Event) -> Transition {
        switch event {
        case let .maximizedDetected(generation, at, nativeFrame, targetFrame):
            guard isValid(frame: nativeFrame), isValid(frame: targetFrame) else {
                return Transition(state: state, action: .none)
            }

            switch state {
            case .idle:
                return beginWrite(
                    generation: generation,
                    nativeFrame: nativeFrame,
                    targetFrame: targetFrame,
                    reliftCount: 0,
                    standoffRounds: 0
                )

            case let .writing(attempt):
                // 쓰기가 진행 중이면 관찰 세대만 갱신하고 조정 경로 복구와 재조정은 진행 중인 쓰기에 맡김.
                guard generation > attempt.latestObservationGeneration else {
                    return Transition(state: state, action: .none)
                }
                return Transition(
                    state: writingAttempt(attempt, observing: generation),
                    action: .none
                )

            case let .lifted(session):
                guard generation > session.generation else {
                    return Transition(state: state, action: .none)
                }
                guard at - session.settledAt <= appReassertWindow else {
                    // 조정 완료 후 충분히 지난 최대화는 새 사용자 조작으로 처리해 재조정 횟수와 회차 초기화.
                    return beginWrite(
                        generation: generation,
                        nativeFrame: nativeFrame,
                        targetFrame: targetFrame,
                        reliftCount: 0,
                        standoffRounds: 0
                    )
                }
                return beginReliftOrAbandon(
                    generation: generation,
                    at: at,
                    nativeFrame: nativeFrame,
                    targetFrame: targetFrame,
                    reliftCount: session.reliftCount,
                    standoffRounds: session.standoffRounds
                )

            case let .abandoned(session):
                guard generation >= session.generation else {
                    return Transition(state: state, action: .none)
                }
                if shouldReopenAbandoned(session, at: at) {
                    // 포기 상태의 대기 시간이 지난 뒤 한도가 남아 있으면 재조정 회차를 하나 늘려 다시 시작.
                    return beginWrite(
                        generation: generation,
                        nativeFrame: nativeFrame,
                        targetFrame: targetFrame,
                        reliftCount: 0,
                        standoffRounds: min(session.standoffRounds + 1, maximumStandoffRounds)
                    )
                }
                return Transition(
                    state: .abandoned(
                        AbandonedSession(
                            generation: generation,
                            nativeFrame: nativeFrame,
                            adjustedFrame: targetFrame,
                            reliftCount: session.reliftCount,
                            reason: session.reason,
                            abandonedAt: session.abandonedAt,
                            standoffRounds: session.standoffRounds
                        )
                    ),
                    action: .none
                )
            }

        case let .writeFinished(generation, at, actualFrame, reliftCount):
            guard case let .writing(attempt) = state,
                attempt.generation == generation
            else {
                return Transition(state: state, action: .none)
            }
            guard reliftCount >= attempt.reliftCount,
                reliftCount <= maximumReliftCount,
                framesMatch(actualFrame, attempt.targetFrame)
            else {
                let abandoned = AbandonedSession(
                    generation: max(generation, attempt.latestObservationGeneration),
                    nativeFrame: attempt.nativeFrame,
                    adjustedFrame: attempt.targetFrame,
                    reliftCount: max(attempt.reliftCount, reliftCount),
                    reason: .writeFailed,
                    abandonedAt: at,
                    standoffRounds: attempt.standoffRounds
                )
                return Transition(state: .abandoned(abandoned), action: .abandon(.writeFailed))
            }
            return Transition(
                state: .lifted(
                    LiftedSession(
                        generation: max(generation, attempt.latestObservationGeneration),
                        nativeFrame: attempt.nativeFrame,
                        adjustedFrame: attempt.targetFrame,
                        reliftCount: reliftCount,
                        settledAt: at,
                        standoffRounds: attempt.standoffRounds
                    )
                ),
                action: .none
            )

        case let .writeFailed(generation, at, reliftCount):
            return abandonWritingAttempt(
                state: state,
                generation: generation,
                at: at,
                reliftCount: reliftCount,
                reason: .writeFailed
            )

        case let .reliftLimitReached(generation, at, reliftCount):
            return abandonWritingAttempt(
                state: state,
                generation: generation,
                at: at,
                reliftCount: reliftCount,
                reason: .reliftLimitReached
            )

        case let .nonMaximizedObserved(generation, at, frame):
            guard isValid(frame: frame) else {
                return Transition(state: state, action: .none)
            }
            switch state {
            case .idle:
                return Transition(state: state, action: .none)

            case let .writing(attempt):
                guard generation >= attempt.latestObservationGeneration else {
                    return Transition(state: state, action: .none)
                }
                switch frameClassification(
                    of: frame,
                    nativeFrame: attempt.nativeFrame,
                    targetFrame: attempt.targetFrame
                ) {
                case .target, .managedTrajectory:
                    return Transition(
                        state: writingAttempt(attempt, observing: generation),
                        action: .none
                    )
                case .native:
                    // 쓰기 중 원래 크기가 돌아오면 이미 실행 중인 AX 작업에서 순차 처리.
                    return Transition(
                        state: writingAttempt(attempt, observing: generation),
                        action: .none
                    )
                case .external:
                    return Transition(state: .idle, action: .clear)
                }

            case let .lifted(session):
                guard generation >= session.generation else {
                    return Transition(state: state, action: .none)
                }
                switch frameClassification(
                    of: frame,
                    nativeFrame: session.nativeFrame,
                    targetFrame: session.adjustedFrame
                ) {
                case .external:
                    return Transition(state: .idle, action: .clear)
                case .native:
                    guard generation > session.generation else {
                        return Transition(state: state, action: .none)
                    }
                    guard at - session.settledAt <= appReassertWindow else {
                        // 충분한 시간이 지나 다시 최대화되면 중간 프레임이 관찰되지 않아도 새 세션으로 처리.
                        return beginWrite(
                            generation: generation,
                            nativeFrame: session.nativeFrame,
                            targetFrame: session.adjustedFrame,
                            reliftCount: 0,
                            standoffRounds: 0
                        )
                    }
                    return beginReliftOrAbandon(
                        generation: generation,
                        at: at,
                        nativeFrame: session.nativeFrame,
                        targetFrame: session.adjustedFrame,
                        reliftCount: session.reliftCount,
                        standoffRounds: session.standoffRounds
                    )
                case .target, .managedTrajectory:
                    // 조정 완료 후 앱의 즉각적인 재배치 없이 안정된 경우 반복 조정 회차 초기화.
                    let healedRounds =
                        at - session.settledAt > appReassertWindow
                        ? 0 : session.standoffRounds
                    return Transition(
                        state: .lifted(
                            LiftedSession(
                                generation: generation,
                                nativeFrame: session.nativeFrame,
                                adjustedFrame: session.adjustedFrame,
                                reliftCount: session.reliftCount,
                                settledAt: session.settledAt,
                                standoffRounds: healedRounds
                            )
                        ),
                        action: .none
                    )
                }

            case let .abandoned(session):
                guard generation >= session.generation else {
                    return Transition(state: state, action: .none)
                }
                switch frameClassification(
                    of: frame,
                    nativeFrame: session.nativeFrame,
                    targetFrame: session.adjustedFrame
                ) {
                case .external:
                    return Transition(state: .idle, action: .clear)
                case .native:
                    if shouldReopenAbandoned(session, at: at) {
                        return beginWrite(
                            generation: generation,
                            nativeFrame: session.nativeFrame,
                            targetFrame: session.adjustedFrame,
                            reliftCount: 0,
                            standoffRounds: min(session.standoffRounds + 1, maximumStandoffRounds)
                        )
                    }
                    return Transition(
                        state: .abandoned(refreshedAbandoned(session, observing: generation)),
                        action: .none
                    )
                case .target, .managedTrajectory:
                    return Transition(
                        state: .abandoned(refreshedAbandoned(session, observing: generation)),
                        action: .none
                    )
                }
            }

        case let .windowUnavailable(generation):
            guard let stateGeneration = stateGeneration(of: state), generation >= stateGeneration else {
                return Transition(state: state, action: .none)
            }
            return Transition(state: .idle, action: .clear)

        case let .detourReturnObserved(generation, at, nativeFrame, targetFrame, standoffRounds):
            guard case .idle = state,
                isValid(frame: nativeFrame),
                isValid(frame: targetFrame),
                standoffRounds >= 0
            else {
                return Transition(state: state, action: .none)
            }
            let rounds = min(standoffRounds + 1, maximumStandoffRounds)
            guard rounds < maximumStandoffRounds else {
                let abandoned = AbandonedSession(
                    generation: generation,
                    nativeFrame: nativeFrame,
                    adjustedFrame: targetFrame,
                    reliftCount: maximumReliftCount,
                    reason: .reliftLimitReached,
                    abandonedAt: at,
                    standoffRounds: rounds
                )
                return Transition(state: .abandoned(abandoned), action: .abandon(.reliftLimitReached))
            }
            return beginWrite(
                generation: generation,
                nativeFrame: nativeFrame,
                targetFrame: targetFrame,
                reliftCount: 0,
                standoffRounds: rounds
            )
        }
    }

    /// 앱의 응답으로 보류된 창이 제한 시간 안에 원래 크기로 되돌아왔는지 확인.
    static func isDetourReturn(clearedAt: TimeInterval, at: TimeInterval) -> Bool {
        at - clearedAt <= appReassertWindow
    }

    /// 쓰기가 끝난 뒤 앱의 응답 시간 범위를 벗어난 외부 프레임을 사용자 조작으로 분류. 진행 중인 쓰기는 제외.
    static func externalFrameIsUserEra(state: SessionState, at: TimeInterval) -> Bool {
        switch state {
        case let .lifted(session):
            return at - session.settledAt > appReassertWindow
        case let .abandoned(session):
            return at - session.abandonedAt > appReassertWindow
        case .writing, .idle:
            return false
        }
    }

    /// 전체 화면 감지와 구분해 조정 후보 선별. 기존 최대화 모드의 너비 기준을 유지하고 이미 조정한 분할·일반 창도 계속 추적.
    static func isLiftCandidate(
        quartzFrame: CGRect,
        isTracked: Bool,
        context: WindowLiftAvoidanceContext,
        modes: Modes
    ) -> Bool {
        if modes.maximized, !modes.general, quartzFrame.width > context.screenCGFrame.width * 0.7 { return true }
        guard modes.tiles || modes.general else { return false }
        if isTracked { return true }
        let frame = appKitFrame(fromQuartz: quartzFrame, primaryScreenHeight: context.primaryScreenHeight)
        return context.geometry.isLiftEligible(frame, modes: modes)
    }

    // MARK: - 사용자의 창 확대·복원 판정

    /// 확대 애니메이션의 중간 프레임을 사용자 크기로 저장하지 않도록 안정된 상태를 확인하는 시간.
    static let userFrameConfirmationInterval: TimeInterval = 0.5
    /// 이중 클릭 이후 최대화 애니메이션과 감지 지연을 감안해 같은 조작으로 인정할 시간.
    static let zoomToggleClickWindow: TimeInterval = 1.5
    /// 제목 표시줄·브라우저 탭·통합 도구 막대에서 이중 클릭으로 확대할 수 있는 창 상단 영역 높이.
    static let zoomToggleRegionHeight: CGFloat = 100

    /// 창 겹침 조정이 시스템의 최대화 해제 크기를 바꿀 수 있어 최대화 이전의 안정된 프레임을 별도 보관.
    struct UserFrameMemory: Equatable {
        private(set) var confirmed: CGRect?
        private(set) var candidate: CGRect
        private(set) var candidateSince: TimeInterval

        init(frame: CGRect, at now: TimeInterval) {
            candidate = frame
            candidateSince = now
        }

        /// 사용자가 복원한 직후에는 요청값을 기준으로 기억. 앱이 800pt 요청을 801pt로 적용해도 오차가 반복 누적되지 않도록 함.
        init(confirmed frame: CGRect, at now: TimeInterval) {
            confirmed = frame
            candidate = frame
            candidateSince = now
        }

        /// 후보가 안정된 동안만 확인 시간을 누적해 확대·복원 도중의 일시적인 프레임 제외.
        mutating func observe(_ frame: CGRect, at now: TimeInterval) {
            if framesMatch(frame, candidate) {
                if now - candidateSince >= userFrameConfirmationInterval {
                    confirmed = candidate
                }
            } else {
                // 늦게 도착한 애니메이션 프레임 뒤에 관찰한 값이 기준 오차 안이면 요청했던 사용자 크기로 고정.
                candidate = confirmed.map { framesMatch(frame, $0) ? $0 : frame } ?? frame
                candidateSince = now
            }
        }
    }

    struct DoubleClick: Equatable {
        /// AppKit 전역 좌표의 클릭 위치.
        let location: CGPoint
        let at: TimeInterval
    }

    /// 창 감시 주기인 50ms마다 왼쪽 버튼 누름 횟수를 비교해 이중 클릭 감지. 상시 이벤트 감시로 인한 메뉴 지연 방지.
    struct ClickCounterSampler: Equatable {
        private(set) var lastCount: UInt32?
        private(set) var pendingClick: DoubleClick?

        /// 한 표본에 두 번의 클릭이 들어오거나 연속 표본의 클릭이 시간 조건을 충족하면 이중 클릭 반환.
        mutating func sample(
            count: UInt32,
            location: CGPoint,
            at now: TimeInterval,
            doubleClickInterval: TimeInterval
        ) -> DoubleClick? {
            defer { lastCount = count }
            guard let lastCount else { return nil }
            let delta = count &- lastCount
            guard delta > 0 else { return nil }
            let click = DoubleClick(location: location, at: now)
            if delta >= 2 {
                pendingClick = nil
                return click
            }
            if let pendingClick, now - pendingClick.at <= doubleClickInterval {
                self.pendingClick = nil
                return click
            }
            pendingClick = click
            return nil
        }

        /// 감시가 멈춘 동안 발생한 클릭이 다음 이중 클릭으로 합산되지 않도록 기준값 초기화.
        mutating func reset() {
            lastCount = nil
            pendingClick = nil
        }
    }

    /// 창 조정이 끝난 뒤 제목 영역에 발생한 이중 클릭만 최대화 해제로 인정. 처음 최대화한 클릭을 다시 처리하지 않도록 완료 시각과 비교.
    static func isUserZoomToggle(
        _ doubleClick: DoubleClick?,
        liftedFrame: CGRect,
        settledAt: TimeInterval,
        at now: TimeInterval
    ) -> Bool {
        guard let doubleClick,
            isValid(frame: liftedFrame),
            doubleClick.at > settledAt,
            now - doubleClick.at >= 0,
            now - doubleClick.at <= zoomToggleClickWindow,
            liftedFrame.contains(doubleClick.location)
        else {
            return false
        }
        return doubleClick.location.y >= liftedFrame.maxY - zoomToggleRegionHeight
    }

    // MARK: - 창 프레임 애니메이션

    static func easeInOutCubic(_ progress: Double) -> Double {
        guard progress.isFinite else { return 0 }
        let t = min(1, max(0, progress))
        if t < 0.5 {
            return 4 * t * t * t
        }
        let inverse = -2 * t + 2
        return 1 - inverse * inverse * inverse / 2
    }

    static func interpolatedFrame(from start: CGRect, to end: CGRect, progress: Double) -> CGRect {
        let amount = CGFloat(easeInOutCubic(progress))
        func interpolate(_ lhs: CGFloat, _ rhs: CGFloat) -> CGFloat {
            lhs + (rhs - lhs) * amount
        }
        return CGRect(
            x: interpolate(start.minX, end.minX),
            y: interpolate(start.minY, end.minY),
            width: interpolate(start.width, end.width),
            height: interpolate(start.height, end.height)
        )
    }

    /// 최대화 해제 시 위치와 크기를 함께 보간. 1배율 화면에서 반올림 오차가 생기지 않게 정수 단위로 요청.
    static func userRestoreFrame(from start: CGRect, to end: CGRect, progress: Double) -> CGRect {
        let frame = interpolatedFrame(from: start, to: end, progress: progress)
        return CGRect(
            x: frame.minX.rounded(),
            y: frame.minY.rounded(),
            width: frame.width.rounded(),
            height: frame.height.rounded()
        )
    }

    enum RestoreWrite {
        case applied(CGRect)
        case notWritten(current: CGRect?)
        case unverified(current: CGRect?)
    }

    /// 요청한 프레임과 실제로 확인한 프레임만 보관. 위치·크기를 따로 쓰는 AX의 부분 적용도 재개 가능.
    struct FrameRestoreProgress {
        let target: CGRect
        private(set) var lastAcknowledged: CGRect
        private var unverifiedRequest: CGRect?

        init(from start: CGRect, to target: CGRect) {
            self.target = target
            lastAcknowledged = start
        }

        var reachedTarget: Bool { framesMatch(lastAcknowledged, target) }

        mutating func observe(_ frame: CGRect) -> Bool {
            if framesMatch(frame, target) || framesMatch(frame, lastAcknowledged) {
                lastAcknowledged = frame
                return true
            }
            guard let requested = unverifiedRequest else { return false }
            // AXWindowReader는 크기, 위치 순서로 기록하므로 크기만 적용된 상태도 확인할 수 있다.
            let resized = CGRect(origin: lastAcknowledged.origin, size: requested.size)
            guard framesMatch(frame, requested) || framesMatch(frame, resized) else { return false }
            lastAcknowledged = frame
            return true
        }

        mutating func restore(
            animated: Bool,
            write: (CGRect, CGRect) -> RestoreWrite
        ) async -> RestoreOutcome {
            guard !reachedTarget else { return .restored }
            if animated {
                let start = lastAcknowledged
                let startedAt = ProcessInfo.processInfo.systemUptime
                let duration = WindowLiftAvoidance.userRestoreAnimationDuration
                let frameInterval = 1.0 / WindowLiftAvoidance.animationFramesPerSecond
                var nextDeadline = startedAt + frameInterval
                while ProcessInfo.processInfo.systemUptime - startedAt < duration {
                    guard !Task.isCancelled else { return .unreachable }
                    let elapsed = ProcessInfo.processInfo.systemUptime - startedAt
                    let frame = WindowLiftAvoidance.userRestoreFrame(
                        from: start,
                        to: target,
                        progress: elapsed / duration
                    )
                    if let outcome = self.write(frame, using: write) { return outcome }
                    let sleepDuration = nextDeadline - ProcessInfo.processInfo.systemUptime
                    nextDeadline += frameInterval
                    if sleepDuration > 0 {
                        try? await Task.sleep(nanoseconds: UInt64(sleepDuration * 1_000_000_000))
                    }
                }
            }
            let attempts = animated ? 3 : 1
            for attempt in 0..<attempts {
                guard !Task.isCancelled else { return .unreachable }
                if let outcome = self.write(target, using: write) { return outcome }
                if attempt + 1 < attempts { try? await Task.sleep(nanoseconds: 50_000_000) }
            }
            return .unreachable
        }

        /// 완료·외부 변경은 큐에서 제거하고 AX 실패는 기존 재시도 대상으로 반환. 중간 프레임 확인 시 계속 진행.
        private mutating func write(
            _ frame: CGRect,
            using writeFrame: (CGRect, CGRect) -> RestoreWrite
        ) -> RestoreOutcome? {
            let current: CGRect?
            switch writeFrame(frame, lastAcknowledged) {
            case let .applied(actual):
                unverifiedRequest = nil
                lastAcknowledged = actual
                return reachedTarget ? .restored : nil
            case let .unverified(observed):
                unverifiedRequest = frame
                current = observed
            case let .notWritten(observed):
                current = observed
            }
            guard let current else { return .unreachable }
            guard observe(current) else { return .handled }
            return reachedTarget ? .restored : nil
        }
    }

    /// 남은 애니메이션 시간만 0~1로 환산해 기준 프레임이 바뀌어도 기존 종료 시각 유지.
    static func rebasedAnimationProgress(
        _ overallProgress: Double,
        startingAt segmentStart: Double
    ) -> Double {
        guard overallProgress.isFinite, segmentStart.isFinite else { return 0 }
        let overall = min(1, max(0, overallProgress))
        let start = min(1, max(0, segmentStart))
        guard start < 1 else { return 1 }
        return min(1, max(0, (overall - start) / (1 - start)))
    }

    // MARK: - 쓰기 실패 복구와 사라진 창 정리

    enum RollbackDecision: Equatable {
        case notNeeded
        case restore(CGRect)
        /// 프레임이 사라지거나 마지막 쓰기와 다르면 외부 변경 가능성이 있어 현재 상태 보존.
        case preserveCurrent
    }

    /// 취소 전에 쓴 프레임이 아직 그대로인 경우에만 원래 프레임으로 복원.
    static func rollbackDecision(
        originalFrame: CGRect,
        attemptedFrame: CGRect,
        currentFrame: CGRect?
    ) -> RollbackDecision {
        guard let currentFrame else { return .preserveCurrent }
        if framesMatch(currentFrame, originalFrame) { return .notNeeded }
        if framesMatch(currentFrame, attemptedFrame) { return .restore(originalFrame) }
        return .preserveCurrent
    }

    /// 컨트롤러가 AX 오류를 실제 프레임이 있는 불일치와 복구할 수 없는 쓰기 오류로 분류.
    enum AnimationWriteFailure: Equatable {
        case initialFrameMismatch(actualFrame: CGRect)
        case terminalWriteFailure
    }

    enum AnimationWriteFailureDecision: Equatable {
        case complete(actualFrame: CGRect)
        case continueFromActual(actualFrame: CGRect)
        case clearSession(preservingFrame: CGRect)
        case restartFromNative(nativeFrame: CGRect, nextReliftCount: Int)
        case reliftLimitReached(actualFrame: CGRect, reliftCount: Int)
        case abandonWriteFailed
    }

    /// 중단된 애니메이션을 계속할지 실제 프레임으로 판단. 1배율 화면에서 첫 약 2pt 변화가 아직 반영되지 않았을 때 재조정 횟수를 소모하지 않도록 마지막 확인값도 비교.
    static func animationWriteFailureDecision(
        _ failure: AnimationWriteFailure,
        nativeFrame: CGRect,
        targetFrame: CGRect,
        reliftCount: Int,
        lastAcknowledgedFrame: CGRect? = nil
    ) -> AnimationWriteFailureDecision {
        guard reliftCount >= 0 else { return .abandonWriteFailed }

        switch failure {
        case .terminalWriteFailure:
            return .abandonWriteFailed

        case let .initialFrameMismatch(actualFrame):
            guard isValid(frame: actualFrame),
                isValid(frame: nativeFrame),
                isValid(frame: targetFrame)
            else {
                return .abandonWriteFailed
            }
            if framesMatch(actualFrame, targetFrame) {
                return .complete(actualFrame: actualFrame)
            }
            // 첫 쓰기에서 마지막 확인값과 원래 크기는 같으므로 그대로인 경우를 먼저 처리해 재조정 횟수 보존.
            if let lastAcknowledgedFrame,
                isValid(frame: lastAcknowledgedFrame),
                framesMatch(actualFrame, lastAcknowledgedFrame)
            {
                return .continueFromActual(actualFrame: actualFrame)
            }
            switch frameClassification(
                of: actualFrame,
                nativeFrame: nativeFrame,
                targetFrame: targetFrame
            ) {
            case .target:
                return .complete(actualFrame: actualFrame)
            case .native:
                guard reliftCount < maximumReliftCount else {
                    return .reliftLimitReached(
                        actualFrame: actualFrame,
                        reliftCount: reliftCount
                    )
                }
                return .restartFromNative(
                    nativeFrame: actualFrame,
                    nextReliftCount: reliftCount + 1
                )
            case .managedTrajectory:
                return .continueFromActual(actualFrame: actualFrame)
            case .external:
                return .clearSession(preservingFrame: actualFrame)
            }
        }
    }

    static func deadWindowKeys(
        tracked: Set<WindowKey>,
        live: Set<WindowKey>
    ) -> Set<WindowKey> {
        tracked.subtracting(live)
    }

    /// 늦게 도착한 전체 목록이 최신 개별 관찰에서 살아 있던 창을 지우지 않도록 관찰 세대 비교.
    static func prunableDeadWindowKeys(
        tracked: Set<WindowKey>,
        live: Set<WindowKey>,
        observationGeneration: UInt64,
        observationWatermarks: [WindowKey: UInt64]
    ) -> Set<WindowKey> {
        deadWindowKeys(tracked: tracked, live: live).filter {
            observationGeneration > (observationWatermarks[$0] ?? 0)
        }
    }

    static func prunedStates<Value>(
        _ states: [WindowKey: Value],
        liveWindowKeys: Set<WindowKey>
    ) -> [WindowKey: Value] {
        states.filter { liveWindowKeys.contains($0.key) }
    }

    // MARK: - 화면 좌표 변환

    static func appKitFrame(fromQuartz frame: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: frame.minX,
            y: primaryScreenHeight - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }

    static func quartzFrame(fromAppKit frame: CGRect, primaryScreenHeight: CGFloat) -> CGRect {
        CGRect(
            x: frame.minX,
            y: primaryScreenHeight - frame.maxY,
            width: frame.width,
            height: frame.height
        )
    }

    private static func adjustedFrame(for frame: CGRect, targetBottom: CGFloat) -> CGRect? {
        guard isValid(frame: frame), targetBottom.isFinite,
            targetBottom > frame.minY + verificationTolerance,
            targetBottom < frame.maxY - verificationTolerance
        else {
            return nil
        }
        return CGRect(
            x: frame.minX,
            y: targetBottom,
            width: frame.width,
            height: frame.maxY - targetBottom
        )
    }

    private static func beginWrite(
        generation: UInt64,
        nativeFrame: CGRect,
        targetFrame: CGRect,
        reliftCount: Int,
        standoffRounds: Int
    ) -> Transition {
        let attempt = WriteAttempt(
            generation: generation,
            latestObservationGeneration: generation,
            nativeFrame: nativeFrame,
            targetFrame: targetFrame,
            reliftCount: reliftCount,
            standoffRounds: standoffRounds
        )
        return Transition(
            state: .writing(attempt),
            action: .write(
                targetFrame: targetFrame,
                rollbackFrame: nativeFrame,
                generation: generation,
                isRelift: attempt.isRelift
            )
        )
    }

    /// 앱이 원래 크기를 다시 적용했을 때 재조정 한도가 남았는지 확인.
    private static func beginReliftOrAbandon(
        generation: UInt64,
        at: TimeInterval,
        nativeFrame: CGRect,
        targetFrame: CGRect,
        reliftCount: Int,
        standoffRounds: Int
    ) -> Transition {
        guard reliftCount < maximumReliftCount else {
            let abandoned = AbandonedSession(
                generation: generation,
                nativeFrame: nativeFrame,
                adjustedFrame: targetFrame,
                reliftCount: reliftCount,
                reason: .reliftLimitReached,
                abandonedAt: at,
                standoffRounds: standoffRounds
            )
            return Transition(
                state: .abandoned(abandoned),
                action: .abandon(.reliftLimitReached)
            )
        }
        return beginWrite(
            generation: generation,
            nativeFrame: nativeFrame,
            targetFrame: targetFrame,
            reliftCount: reliftCount + 1,
            standoffRounds: standoffRounds
        )
    }

    private static func abandonWritingAttempt(
        state: SessionState,
        generation: UInt64,
        at: TimeInterval,
        reliftCount: Int,
        reason: AbandonReason
    ) -> Transition {
        guard case let .writing(attempt) = state,
            attempt.generation == generation
        else {
            return Transition(state: state, action: .none)
        }
        let finalReliftCount = max(attempt.reliftCount, reliftCount)
        let abandoned = AbandonedSession(
            generation: max(generation, attempt.latestObservationGeneration),
            nativeFrame: attempt.nativeFrame,
            adjustedFrame: attempt.targetFrame,
            reliftCount: finalReliftCount,
            reason: reason,
            abandonedAt: at,
            standoffRounds: attempt.standoffRounds
        )
        return Transition(state: .abandoned(abandoned), action: .abandon(reason))
    }

    /// 앱 응답 시간이 지나고 재시도 한도가 남은 포기 세션만 재시작. 한도에 닿으면 외부 프레임으로 세션이 끝날 때까지 대기.
    private static func shouldReopenAbandoned(_ session: AbandonedSession, at: TimeInterval) -> Bool {
        session.standoffRounds < maximumStandoffRounds && at - session.abandonedAt > appReassertWindow
    }

    /// 포기 시각·누적 회차·사유·프레임을 유지하고 관찰 세대만 갱신.
    private static func refreshedAbandoned(
        _ session: AbandonedSession,
        observing generation: UInt64
    ) -> AbandonedSession {
        AbandonedSession(
            generation: generation,
            nativeFrame: session.nativeFrame,
            adjustedFrame: session.adjustedFrame,
            reliftCount: session.reliftCount,
            reason: session.reason,
            abandonedAt: session.abandonedAt,
            standoffRounds: session.standoffRounds
        )
    }

    private static func stateGeneration(of state: SessionState) -> UInt64? {
        switch state {
        case .idle:
            return nil
        case let .writing(attempt):
            return attempt.latestObservationGeneration
        case let .lifted(session):
            return session.generation
        case let .abandoned(session):
            return session.generation
        }
    }

    /// 창 면적의 절반 이상이 걸친 첫 화면에 배정. 해당 화면이 없으면 겹침이 가장 큰 화면을 선택하고 겹침이 없으면 제외.
    static func owningContextIndex(for quartzFrame: CGRect, screenCGFrames: [CGRect]) -> Int? {
        guard isValid(frame: quartzFrame) else { return nil }
        let area = quartzFrame.width * quartzFrame.height
        var best: (index: Int, overlap: CGFloat)?
        for (index, screen) in screenCGFrames.enumerated() {
            guard isValid(frame: screen) else { continue }
            let overlap = quartzFrame.intersection(screen)
            guard !overlap.isNull, !overlap.isEmpty else { continue }
            let overlapArea = overlap.width * overlap.height
            if overlapArea >= area * 0.5 { return index }
            if best == nil || overlapArea > best!.overlap { best = (index, overlapArea) }
        }
        return best?.index
    }

    private static func isValid(frame: CGRect) -> Bool {
        frame.minX.isFinite
            && frame.minY.isFinite
            && frame.width.isFinite
            && frame.height.isFinite
            && frame.width > 0
            && frame.height > 0
    }

    private static func writingAttempt(
        _ attempt: WriteAttempt,
        observing generation: UInt64
    ) -> SessionState {
        .writing(
            WriteAttempt(
                generation: attempt.generation,
                latestObservationGeneration: max(generation, attempt.latestObservationGeneration),
                nativeFrame: attempt.nativeFrame,
                targetFrame: attempt.targetFrame,
                reliftCount: attempt.reliftCount,
                standoffRounds: attempt.standoffRounds
            )
        )
    }
}

extension WindowLiftAvoidance {
    enum RestoreOutcome: Equatable {
        case restored
        case handled
        case unreachable
        case waitingForMouseRelease
    }

    /// 드래그가 끝날 때까지 기다리고, 응답 없는 창은 간격을 늘려 세 번 재시도한 뒤 이번 복원 종료.
    static func drainRestorations(
        for keys: Set<WindowKey>,
        mouseIsDown: () -> Bool,
        restore: (Set<WindowKey>) async -> [WindowKey: RestoreOutcome]
    ) async {
        var pending = keys
        let retryDelays: [UInt64] = [100_000_000, 500_000_000, 2_000_000_000]
        var unavailableRetries: [WindowKey: Int] = [:]
        while !pending.isEmpty, !Task.isCancelled {
            let remaining = await restore(pending)
            pending.removeAll()
            var waitsForMouse = false
            var retryDelay: UInt64 = 100_000_000
            for (key, outcome) in remaining {
                switch outcome {
                case .restored, .handled:
                    break
                case .unreachable:
                    let retry = unavailableRetries[key, default: 0]
                    if retry < retryDelays.count {
                        pending.insert(key)
                        unavailableRetries[key] = retry + 1
                        retryDelay = max(retryDelay, retryDelays[retry])
                    }
                case .waitingForMouseRelease:
                    pending.insert(key)
                    waitsForMouse = true
                }
            }
            guard !pending.isEmpty else { return }
            do {
                try await Task.sleep(nanoseconds: retryDelay)
                while waitsForMouse && mouseIsDown() { try await Task.sleep(nanoseconds: 100_000_000) }
            } catch {
                return
            }
        }
    }

    enum GeneralWindowObservation: Equatable {
        case keep
        case relinquish
        case suppress
    }

    /// 확인된 프레임이 바뀌면 사용자 드래그는 세션을 내주고 앱의 재배치는 반복 조정을 보류.
    static func generalWindowObservation(
        at frame: CGRect,
        target: CGRect,
        userDraggedWindow: Bool
    ) -> GeneralWindowObservation {
        if generalWindowCanRestore(current: frame, applied: target) { return .keep }
        return userDraggedWindow ? .relinquish : .suppress
    }

    /// 사용자가 1pt만 움직여도 일반 창 복원이 덮어쓰지 않도록 0.5pt 오차만 허용.
    static func generalWindowCanRestore(current: CGRect, applied: CGRect) -> Bool {
        framesMatch(current, applied, tolerance: 0.5)
    }
}
