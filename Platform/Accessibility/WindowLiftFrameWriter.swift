import ApplicationServices
import CoreGraphics
import Foundation

/// 한 AX 창에 요청한 크기를 적용하고, 쓰기가 실패하거나 취소되면 이 작업이 변경한 프레임만 복원.
struct WindowLiftFrameWriter {
    struct Anomaly {
        let reason: AXWindowFrameWriteFailure
        let rollback: AXWindowFrameRollbackResult
        let decision: WindowLiftAvoidance.AnimationWriteFailureDecision
        let progress: Double
    }

    enum Outcome {
        case completed(CGRect, reliftCount: Int, anomalies: [Anomaly])
        case externalFrame(CGRect, anomalies: [Anomaly])
        case reliftLimitReached(CGRect, reliftCount: Int, anomalies: [Anomaly])
        case failed(
            reason: AXWindowFrameWriteFailure,
            rollback: AXWindowFrameRollbackResult,
            progress: Double,
            reliftCount: Int,
            anomalies: [Anomaly]
        )
        case cancelled
    }

    private let reader: AXWindowReader
    private let element: AXUIElement
    private let nativeFrame: CGRect
    private let targetFrame: CGRect
    private let primaryScreenHeight: CGFloat
    private let messagingTimeout: TimeInterval

    init(
        reader: AXWindowReader,
        element: AXUIElement,
        nativeFrame: CGRect,
        targetFrame: CGRect,
        primaryScreenHeight: CGFloat,
        messagingTimeout: TimeInterval
    ) {
        self.reader = reader
        self.element = element
        self.nativeFrame = nativeFrame
        self.targetFrame = targetFrame
        self.primaryScreenHeight = primaryScreenHeight
        self.messagingTimeout = messagingTimeout
    }

    func write(
        kind: WindowLiftAvoidance.Kind,
        animated: Bool,
        initialReliftCount: Int
    ) async -> Outcome {
        if animated && kind != .general {
            return await writeAnimated(initialReliftCount: initialReliftCount)
        }
        return await writeImmediately(generalWindow: kind == .general, initialReliftCount: initialReliftCount)
    }

    private func writeImmediately(generalWindow: Bool, initialReliftCount: Int) async -> Outcome {
        let mouseDownCount = CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
        guard !Task.isCancelled else { return .cancelled }
        if generalWindow && CGEventSource.buttonState(.combinedSessionState, button: .left) { return .cancelled }
        let result = reader.setSize(
            targetFrame.size,
            for: element,
            messagingTimeout: messagingTimeout,
            verificationTolerance: generalWindow ? 0.5 : WindowLiftAvoidance.verificationTolerance,
            onlyIfCurrentMatches: nativeFrame,
            restoreOnFailureTo: nil,
            preWriteCheck: {
                !Task.isCancelled
                    && (!generalWindow
                        || (!CGEventSource.buttonState(.combinedSessionState, button: .left)
                            && CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                                == mouseDownCount))
            }
        )
        if Task.isCancelled && !generalWindow {
            if case let .success(actualFrame) = result {
                rollbackCancelledWrite(attemptedFrame: actualFrame)
            }
            return .cancelled
        }
        switch result {
        case .failure(.writeCancelled, _):
            return .cancelled
        case let .success(actualFrame):
            return completedOrRolledBack(
                actualFrame: actualFrame,
                reliftCount: initialReliftCount,
                anomalies: []
            )

        case let .failure(reason, rollback):
            if generalWindow {
                switch reason {
                case let .initialFrameMismatch(_, actual):
                    // 쓰기 전 다른 앱이 목표 프레임에 먼저 도달했으므로 해당 위치를 복원 대상으로 기록하지 않음.
                    return .externalFrame(actual, anomalies: [])
                case let .verificationMismatch(_, actual):
                    if WindowLiftAvoidance.generalWindowCanRestore(current: actual, applied: nativeFrame) {
                        // 취소해도 이미 수락된 크기 변경의 반영 시간은 기다린 뒤 복원 큐에 결과 전달.
                        await Task.detached { try? await Task.sleep(nanoseconds: 150_000_000) }.value
                        if let landed = reader.frame(of: element, messagingTimeout: messagingTimeout),
                            WindowLiftAvoidance.generalWindowCanRestore(current: landed, applied: targetFrame)
                        {
                            return .completed(landed, reliftCount: initialReliftCount, anomalies: [])
                        }
                        return .failed(
                            reason: .verificationUnavailable,
                            rollback: rollback,
                            progress: 1,
                            reliftCount: initialReliftCount,
                            anomalies: []
                        )
                    }
                    return .externalFrame(actual, anomalies: [])
                default:
                    break
                }
            }
            let decision = animationFailureDecision(
                for: reason,
                reliftCount: initialReliftCount,
                lastAcknowledgedFrame: nativeFrame
            )
            let anomaly = Anomaly(
                reason: reason,
                rollback: rollback,
                decision: decision,
                progress: 1
            )
            switch decision {
            case let .complete(actualFrame):
                return completedOrRolledBack(
                    actualFrame: actualFrame,
                    reliftCount: initialReliftCount,
                    anomalies: [anomaly]
                )
            case let .continueFromActual(actualFrame):
                // 1배율 화면에서는 크기 변경이 늦게 반영될 수 있어 한 번 더 확인한 뒤 세션 종료 여부 결정.
                try? await Task.sleep(nanoseconds: 150_000_000)
                if !Task.isCancelled,
                    let settledFrame = reader.frame(
                        of: element,
                        messagingTimeout: messagingTimeout
                    ),
                    WindowLiftAvoidance.framesMatch(settledFrame, targetFrame)
                {
                    return .completed(settledFrame, reliftCount: initialReliftCount, anomalies: [anomaly])
                }
                return .externalFrame(actualFrame, anomalies: [anomaly])
            case let .clearSession(frame),
                let .restartFromNative(frame, _):
                // 즉시 조정에서는 AX 크기 쓰기를 한 번만 수행. 반영되지 않은 프레임은 다음 CG 관찰에서 다시 판단.
                return .externalFrame(frame, anomalies: [anomaly])
            case let .reliftLimitReached(frame, count):
                return .reliftLimitReached(
                    frame,
                    reliftCount: count,
                    anomalies: [anomaly]
                )
            case .abandonWriteFailed:
                return .failed(
                    reason: reason,
                    rollback: rollback,
                    progress: 1,
                    reliftCount: initialReliftCount,
                    anomalies: [anomaly]
                )
            }
        }
    }

    private func writeAnimated(initialReliftCount: Int) async -> Outcome {
        let frameInterval = 1.0 / WindowLiftAvoidance.animationFramesPerSecond
        var segmentStartFrame = nativeFrame
        var segmentProgressStart = 0.0
        let animationStartedAt = ProcessInfo.processInfo.systemUptime
        var nextDeadline = animationStartedAt + frameInterval
        var expectedFrame = nativeFrame
        var reliftCount = initialReliftCount
        var anomalies: [Anomaly] = []

        while true {
            let now = ProcessInfo.processInfo.systemUptime
            let animationElapsed = now - animationStartedAt
            if animationElapsed >= WindowLiftAvoidance.animationDuration {
                return await finishAnimation(
                    after: expectedFrame,
                    reliftCount: reliftCount,
                    anomalies: anomalies,
                    frameInterval: frameInterval
                )
            }

            let sleepDuration = max(0, nextDeadline - now)
            if sleepDuration > 0 {
                try? await Task.sleep(nanoseconds: UInt64(sleepDuration * 1_000_000_000))
            }
            guard !Task.isCancelled else {
                rollbackCancelledWrite(attemptedFrame: expectedFrame)
                return .cancelled
            }

            let elapsed = ProcessInfo.processInfo.systemUptime - animationStartedAt
            guard elapsed < WindowLiftAvoidance.animationDuration else { continue }
            let overallProgress = max(0, elapsed / WindowLiftAvoidance.animationDuration)
            let progress = WindowLiftAvoidance.rebasedAnimationProgress(
                overallProgress,
                startingAt: segmentProgressStart
            )
            let attemptedFrame = monotonicAttemptedFrame(
                scheduled: WindowLiftAvoidance.interpolatedFrame(
                    from: segmentStartFrame,
                    to: targetFrame,
                    progress: progress
                ),
                current: expectedFrame,
                target: targetFrame
            )
            // 1배율 화면에서 소수점 크기의 반올림·무시로 2pt 검증 오차가 생기지 않도록 정수 크기로 요청.
            let attemptedSize = CGSize(
                width: attemptedFrame.width.rounded(),
                height: attemptedFrame.height.rounded()
            )
            let result = reader.setSize(
                attemptedSize,
                for: element,
                messagingTimeout: messagingTimeout,
                verificationTolerance: WindowLiftAvoidance.verificationTolerance,
                onlyIfCurrentMatches: expectedFrame,
                restoreOnFailureTo: nil
            )
            if Task.isCancelled {
                if case let .success(actualFrame) = result {
                    rollbackCancelledWrite(attemptedFrame: actualFrame)
                }
                return .cancelled
            }
            switch result {
            case let .success(actualFrame):
                expectedFrame = actualFrame
                guard !Task.isCancelled else {
                    rollbackCancelledWrite(attemptedFrame: actualFrame)
                    return .cancelled
                }
            case let .failure(reason, rollback):
                let decision = animationFailureDecision(
                    for: reason,
                    reliftCount: reliftCount,
                    lastAcknowledgedFrame: expectedFrame
                )
                if case let .continueFromActual(actualFrame) = decision {
                    // 아직 적용되지 않았거나 조정 경로 안에 있으면 관찰한 크기를 다음 쓰기의 기준으로 사용.
                    expectedFrame = actualFrame
                } else {
                    let anomaly = Anomaly(
                        reason: reason,
                        rollback: rollback,
                        decision: decision,
                        progress: overallProgress
                    )
                    recordBounded(anomaly, in: &anomalies)
                    switch decision {
                    case let .complete(actualFrame):
                        return completedOrRolledBack(
                            actualFrame: actualFrame,
                            reliftCount: reliftCount,
                            anomalies: anomalies
                        )
                    case .continueFromActual:
                        break
                    case let .clearSession(frame):
                        return .externalFrame(frame, anomalies: anomalies)
                    case let .restartFromNative(frame, nextReliftCount):
                        segmentStartFrame = frame
                        expectedFrame = frame
                        reliftCount = nextReliftCount
                        segmentProgressStart = overallProgress
                        continue
                    case let .reliftLimitReached(frame, count):
                        return .reliftLimitReached(frame, reliftCount: count, anomalies: anomalies)
                    case .abandonWriteFailed:
                        let safeRollback = rollbackAfterAnimationFailure(
                            rollback,
                            currentManagedFrame: expectedFrame
                        )
                        return .failed(
                            reason: reason,
                            rollback: safeRollback,
                            progress: overallProgress,
                            reliftCount: reliftCount,
                            anomalies: anomalies
                        )
                    }
                }
            }

            let elapsedAfterWrite = max(
                0,
                ProcessInfo.processInfo.systemUptime - animationStartedAt
            )
            let completedSlots = floor(elapsedAfterWrite / frameInterval)
            nextDeadline = animationStartedAt + (completedSlots + 1) * frameInterval
        }
    }

    private func finishAnimation(
        after lastFrame: CGRect,
        reliftCount: Int,
        anomalies previousAnomalies: [Anomaly],
        frameInterval: TimeInterval
    ) async -> Outcome {
        var expectedFrame = lastFrame
        var anomalies = previousAnomalies
        // 마지막 프레임도 AX 응답보다 늦게 적용될 수 있어 재시도 횟수 제한.
        var finalStallRetries = 0
        let maxFinalStallRetries = 3

        while true {
            guard !Task.isCancelled else {
                rollbackCancelledWrite(attemptedFrame: expectedFrame)
                return .cancelled
            }
            let result = reader.setSize(
                targetFrame.size,
                for: element,
                messagingTimeout: messagingTimeout,
                verificationTolerance: WindowLiftAvoidance.verificationTolerance,
                onlyIfCurrentMatches: expectedFrame,
                restoreOnFailureTo: nil,
                preWriteCheck: { !Task.isCancelled }
            )
            if Task.isCancelled {
                if case let .success(actualFrame) = result {
                    rollbackCancelledWrite(attemptedFrame: actualFrame)
                }
                return .cancelled
            }
            switch result {
            case let .success(actualFrame):
                return completedOrRolledBack(
                    actualFrame: actualFrame,
                    reliftCount: reliftCount,
                    anomalies: anomalies
                )

            case let .failure(reason, rollback):
                let decision = animationFailureDecision(
                    for: reason,
                    reliftCount: reliftCount,
                    lastAcknowledgedFrame: expectedFrame
                )
                let anomaly = Anomaly(
                    reason: reason,
                    rollback: rollback,
                    decision: decision,
                    progress: 1
                )
                switch decision {
                case let .complete(actualFrame):
                    return completedOrRolledBack(
                        actualFrame: actualFrame,
                        reliftCount: reliftCount,
                        anomalies: anomalies
                    )
                case let .continueFromActual(actualFrame):
                    // 마지막 프레임이 그대로거나 조정 경로에 있으면 한 프레임 간격 뒤 최대 세 번 재시도.
                    if finalStallRetries < maxFinalStallRetries {
                        finalStallRetries += 1
                        expectedFrame = actualFrame
                        try? await Task.sleep(
                            nanoseconds: UInt64(frameInterval * 1_000_000_000)
                        )
                        continue
                    }
                    recordBounded(anomaly, in: &anomalies)
                    let finalRollback = rollbackAfterAnimationFailure(
                        rollback,
                        currentManagedFrame: actualFrame
                    )
                    return .failed(
                        reason: reason,
                        rollback: finalRollback,
                        progress: 1,
                        reliftCount: reliftCount,
                        anomalies: anomalies
                    )
                case let .clearSession(frame):
                    recordBounded(anomaly, in: &anomalies)
                    return .externalFrame(frame, anomalies: anomalies)
                case let .restartFromNative(frame, nextReliftCount):
                    recordBounded(anomaly, in: &anomalies)
                    let safeRollback = rollbackAfterAnimationFailure(
                        rollback,
                        currentManagedFrame: frame
                    )
                    return .failed(
                        reason: reason,
                        rollback: safeRollback,
                        progress: 1,
                        reliftCount: nextReliftCount,
                        anomalies: anomalies
                    )
                case let .reliftLimitReached(frame, count):
                    recordBounded(anomaly, in: &anomalies)
                    return .reliftLimitReached(frame, reliftCount: count, anomalies: anomalies)
                case .abandonWriteFailed:
                    recordBounded(anomaly, in: &anomalies)
                    let safeRollback = rollbackAfterAnimationFailure(
                        rollback,
                        currentManagedFrame: expectedFrame
                    )
                    return .failed(
                        reason: reason,
                        rollback: safeRollback,
                        progress: 1,
                        reliftCount: reliftCount,
                        anomalies: anomalies
                    )
                }
            }
        }
    }

    /// 마지막 AX 프레임이 목표 허용 오차 안에 들어왔는지 확인하고 불일치 시 조건부 복원.
    private func completedOrRolledBack(
        actualFrame: CGRect,
        reliftCount: Int,
        anomalies: [Anomaly]
    ) -> Outcome {
        let actualAppKit = WindowLiftAvoidance.appKitFrame(
            fromQuartz: actualFrame,
            primaryScreenHeight: primaryScreenHeight
        )
        let targetAppKit = WindowLiftAvoidance.appKitFrame(
            fromQuartz: targetFrame,
            primaryScreenHeight: primaryScreenHeight
        )
        guard
            !WindowLiftAvoidance.framesMatch(
                actualAppKit,
                targetAppKit,
                tolerance: WindowLiftAvoidance.verificationTolerance
            )
        else {
            return .completed(actualFrame, reliftCount: reliftCount, anomalies: anomalies)
        }

        let reason = AXWindowFrameWriteFailure.verificationMismatch(
            expected: targetFrame,
            actual: actualFrame
        )
        let rollback = rollbackManagedFrame(currentFrame: actualFrame)
        var finalAnomalies = anomalies
        recordBounded(
            Anomaly(
                reason: reason,
                rollback: rollback,
                decision: .abandonWriteFailed,
                progress: 1
            ),
            in: &finalAnomalies
        )
        return .failed(
            reason: reason,
            rollback: rollback,
            progress: 1,
            reliftCount: reliftCount,
            anomalies: finalAnomalies
        )
    }

    /// AX가 보고한 실제 좌표를 AppKit 좌표로 바꿔 조정 지속·중단 판단에 사용.
    private func animationFailureDecision(
        for reason: AXWindowFrameWriteFailure,
        reliftCount: Int,
        lastAcknowledgedFrame: CGRect
    ) -> WindowLiftAvoidance.AnimationWriteFailureDecision {
        let failure: WindowLiftAvoidance.AnimationWriteFailure
        switch reason {
        // 1배율 화면에서는 약 2pt인 첫 변화가 늦게 반영될 수 있으므로 쓰기 전후 불일치 모두 실제 프레임으로 판단.
        case let .initialFrameMismatch(_, actualFrame),
            let .verificationMismatch(_, actualFrame):
            failure = .initialFrameMismatch(
                actualFrame: WindowLiftAvoidance.appKitFrame(
                    fromQuartz: actualFrame,
                    primaryScreenHeight: primaryScreenHeight
                )
            )
        default:
            failure = .terminalWriteFailure
        }
        let appKitDecision = WindowLiftAvoidance.animationWriteFailureDecision(
            failure,
            nativeFrame: WindowLiftAvoidance.appKitFrame(
                fromQuartz: nativeFrame,
                primaryScreenHeight: primaryScreenHeight
            ),
            targetFrame: WindowLiftAvoidance.appKitFrame(
                fromQuartz: targetFrame,
                primaryScreenHeight: primaryScreenHeight
            ),
            reliftCount: reliftCount,
            lastAcknowledgedFrame: WindowLiftAvoidance.appKitFrame(
                fromQuartz: lastAcknowledgedFrame,
                primaryScreenHeight: primaryScreenHeight
            )
        )
        func quartz(_ frame: CGRect) -> CGRect {
            WindowLiftAvoidance.quartzFrame(
                fromAppKit: frame,
                primaryScreenHeight: primaryScreenHeight
            )
        }
        switch appKitDecision {
        case let .complete(frame):
            return .complete(actualFrame: quartz(frame))
        case let .continueFromActual(frame):
            return .continueFromActual(actualFrame: quartz(frame))
        case let .clearSession(frame):
            return .clearSession(preservingFrame: quartz(frame))
        case let .restartFromNative(frame, nextReliftCount):
            return .restartFromNative(
                nativeFrame: quartz(frame),
                nextReliftCount: nextReliftCount
            )
        case let .reliftLimitReached(frame, count):
            return .reliftLimitReached(
                actualFrame: quartz(frame),
                reliftCount: count
            )
        case .abandonWriteFailed:
            return .abandonWriteFailed
        }
    }

    private func recordBounded(
        _ anomaly: Anomaly,
        in anomalies: inout [Anomaly]
    ) {
        if anomalies.count < 4 {
            anomalies.append(anomaly)
        } else {
            // 기록 한도에 닿으면 초기 이상 징후는 보존하고 마지막 항목만 최신 결과로 교체.
            anomalies[anomalies.count - 1] = anomaly
        }
    }

    /// 앱이 예상보다 먼저 적용한 크기를 유지해 애니메이션이 원래 크기 쪽으로 되돌아가지 않게 함.
    private func monotonicAttemptedFrame(
        scheduled: CGRect,
        current: CGRect,
        target: CGRect
    ) -> CGRect {
        func component(_ scheduled: CGFloat, _ current: CGFloat, _ target: CGFloat) -> CGFloat {
            if target < current { return max(target, min(scheduled, current)) }
            if target > current { return min(target, max(scheduled, current)) }
            return target
        }
        return CGRect(
            origin: scheduled.origin,
            size: CGSize(
                width: component(scheduled.width, current.width, target.width),
                height: component(scheduled.height, current.height, target.height)
            )
        )
    }

    private func rollbackManagedFrame(currentFrame: CGRect) -> AXWindowFrameRollbackResult {
        switch reader.setFrame(
            nativeFrame,
            for: element,
            messagingTimeout: messagingTimeout,
            verificationTolerance: WindowLiftAvoidance.verificationTolerance,
            onlyIfCurrentMatches: currentFrame,
            restoreOnFailureTo: currentFrame
        ) {
        case let .success(actualFrame):
            return .restored(actualFrame: actualFrame)
        case let .failure(reason, _):
            return .failed(
                reason: reason,
                actualFrame: reader.frame(
                    of: element,
                    messagingTimeout: messagingTimeout
                )
            )
        }
    }

    private func rollbackAfterAnimationFailure(
        _ rollback: AXWindowFrameRollbackResult,
        currentManagedFrame: CGRect
    ) -> AXWindowFrameRollbackResult {
        guard rollback == .notRequested,
            !WindowLiftAvoidance.framesMatch(currentManagedFrame, nativeFrame)
        else {
            return rollback
        }
        return rollbackManagedFrame(currentFrame: currentManagedFrame)
    }

    /// 취소 후에도 창이 마지막으로 쓴 프레임에 있을 때만 원래 크기로 복원.
    private func rollbackCancelledWrite(attemptedFrame: CGRect) {
        let currentFrame = reader.frame(of: element, messagingTimeout: messagingTimeout)
        guard
            case let .restore(frame) = WindowLiftAvoidance.rollbackDecision(
                originalFrame: nativeFrame,
                attemptedFrame: attemptedFrame,
                currentFrame: currentFrame
            )
        else {
            return
        }
        _ = reader.setFrame(
            frame,
            for: element,
            messagingTimeout: messagingTimeout,
            verificationTolerance: WindowLiftAvoidance.verificationTolerance,
            onlyIfCurrentMatches: attemptedFrame
        )
    }
}
