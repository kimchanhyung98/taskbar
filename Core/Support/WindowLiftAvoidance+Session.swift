import CoreGraphics
import Foundation

extension WindowLiftAvoidance {
    static let maximumReliftCount = 1
    /// 앱이 약 450ms 안에 원래 크기를 다시 적용하는 경우를 고려해 1초 안의 복귀를 앱의 응답으로 분류. 포기한 세션의 재시작에도 같은 기준 적용.
    static let appReassertWindow: TimeInterval = 1.0
    /// 창 관리자가 반복해서 최대화를 되돌리면 두 회차에서 중단. 외부 프레임이 관찰되거나 창이 사라지면 기록 해제.
    static let maximumStandoffRounds = 2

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

    // MARK: - 사라진 창 정리

    static func deadWindowKeys(
        tracked: Set<WindowKey>,
        live: Set<WindowKey>
    ) -> Set<WindowKey> {
        tracked.subtracting(live)
    }

    /// 늦게 도착한 생존 조회가 최신 개별 관찰에서 살아 있던 창을 지우지 않도록 관찰 세대 비교.
    /// 생존 조회는 `checked`에 있는 창 ID만 확인하므로 조회 시작 뒤 관리하기 시작한 창은 다음 조회까지 유지.
    static func prunableDeadWindowKeys(
        tracked: Set<WindowKey>,
        checked: Set<WindowKey>,
        live: Set<WindowKey>,
        observationGeneration: UInt64,
        observationWatermarks: [WindowKey: UInt64]
    ) -> Set<WindowKey> {
        deadWindowKeys(tracked: tracked.intersection(checked), live: live).filter {
            observationGeneration > (observationWatermarks[$0] ?? 0)
        }
    }

    static func prunedStates<Value>(
        _ states: [WindowKey: Value],
        liveWindowKeys: Set<WindowKey>
    ) -> [WindowKey: Value] {
        states.filter { liveWindowKeys.contains($0.key) }
    }

    // MARK: - 일반 창의 조정 상태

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
