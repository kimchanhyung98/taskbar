import ApplicationServices
import CoreGraphics
import Foundation
import os

extension WindowLiftAvoidanceController {
    nonisolated static let axMessagingTimeout: TimeInterval = 0.1
    /// 인스턴스 없이 실행하는 복원 작업의 로그.
    nonisolated private static let restoreLogger = Logger(
        subsystem: TaskbarIdentity.bundleID,
        category: "WindowLiftAvoidance"
    )

    /// 세션 종료 후에도 쓰기 작업과 복원 큐가 공유하는 적용 프레임과 확인 대기 요청.
    @MainActor final class GeneralWindowWrite {
        var appliedFrame: CGRect?
        var unverifiedFrame: CGRect?
    }

    struct ManagedFrames {
        let kind: WindowLiftAvoidance.Kind
        var generalWrite: GeneralWindowWrite?
        let nativeAppKit: CGRect
        let targetAppKit: CGRect
        let nativeQuartz: CGRect
        let targetQuartz: CGRect
        let primaryScreenHeight: CGFloat
    }

    @MainActor final class PendingRestoration {
        let frames: ManagedFrames
        /// 복원 등록 뒤 PID가 재사용됐는지 확인하는 데 쓰는 프로세스 시작 시각.
        fileprivate let processStart: timeval?
        let userFrame: CGRect?
        fileprivate var progress: WindowLiftAvoidance.FrameRestoreProgress?

        init(frames: ManagedFrames, processStart: timeval?, userFrame: CGRect? = nil) {
            self.frames = frames
            self.processStart = processStart
            self.userFrame = userFrame
        }
    }

    enum ValidationStage: String {
        case candidateMoved
        case handleUnavailable
        case roleUnavailable
        case unsupportedRole
        case fullscreen
        case minimized
        case frameUnavailable
        case frameMismatch
        case capabilityUnavailable
        case sizeNotSettable
    }

    enum ValidationOutcome {
        case ready(AXWindowHandle)
        case transient(ValidationStage)
        case unsupported(ValidationStage)
    }

    /// CG·AX 프레임의 안정성, 창 역할, 최소화·전체 화면 상태와 크기 쓰기 권한을 순서대로 확인.
    nonisolated static func validatedHandle(
        reader: AXWindowReader,
        candidate: WindowLiftCGCandidate,
        detectedAt: TimeInterval,
        requiresMainWindow: Bool
    ) async -> ValidationOutcome {
        let schedule = WindowLiftAvoidance.PollSchedule.standard
        var lastTransientStage: ValidationStage = .handleUnavailable

        for index in schedule.deadlines.indices {
            guard !Task.isCancelled else { return .transient(lastTransientStage) }
            let elapsed = ProcessInfo.processInfo.systemUptime - detectedAt
            if let delay = schedule.remainingDelay(for: index, elapsed: elapsed), delay > 0 {
                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            }
            guard !Task.isCancelled else { return .transient(lastTransientStage) }
            guard let confirmedCGFrame = WindowLiftCGWindowProbe.frame(for: candidate.key) else {
                lastTransientStage = .candidateMoved
                continue
            }
            guard
                let handle = reader.captureHandle(
                    forPID: candidate.key.pid,
                    cgWindowID: candidate.key.cgWindowID,
                    messagingTimeout: axMessagingTimeout
                )
            else {
                lastTransientStage = .handleUnavailable
                continue
            }

            let element = handle.element
            guard
                let role = reader.stringAttribute(
                    kAXRoleAttribute as CFString,
                    from: element,
                    maxAttempts: 1
                )
            else {
                lastTransientStage = .roleUnavailable
                continue
            }
            guard role == (kAXWindowRole as String) else { return .unsupported(.unsupportedRole) }
            if requiresMainWindow {
                let subrole = reader.stringAttribute(kAXSubroleAttribute as CFString, from: element, maxAttempts: 1)
                guard AXTaskbarWindowRules.isMainWindow(role: role, subrole: subrole, bounds: confirmedCGFrame)
                else { return .unsupported(.unsupportedRole) }
            }
            if reader.boolAttribute("AXFullScreen" as CFString, from: element, maxAttempts: 1) == true {
                guard index == schedule.deadlines.index(before: schedule.deadlines.endIndex) else {
                    lastTransientStage = .fullscreen
                    continue
                }
                return .unsupported(.fullscreen)
            }
            if reader.boolAttribute(
                kAXMinimizedAttribute as CFString,
                from: element,
                maxAttempts: 1
            ) == true {
                guard index == schedule.deadlines.index(before: schedule.deadlines.endIndex) else {
                    lastTransientStage = .minimized
                    continue
                }
                return .unsupported(.minimized)
            }
            guard
                let confirmedAXFrame = reader.frame(
                    of: element,
                    messagingTimeout: axMessagingTimeout
                )
            else {
                lastTransientStage = .frameUnavailable
                continue
            }

            switch reader.frameSettableStatus(
                of: element,
                messagingTimeout: axMessagingTimeout
            ).size {
            case .settable:
                break
            case .notSettable:
                return .unsupported(.sizeNotSettable)
            case .unread:
                lastTransientStage = .capabilityUnavailable
                continue
            }

            guard
                WindowLiftAvoidance.samplesAreStable(
                    initialCGFrame: candidate.quartzFrame,
                    confirmedCGFrame: confirmedCGFrame,
                    confirmedAXFrame: confirmedAXFrame
                )
            else {
                lastTransientStage =
                    WindowLiftAvoidance.samplesAreStable(
                        confirmedCGFrame,
                        comparedTo: candidate.quartzFrame
                    ) ? .frameMismatch : .candidateMoved
                continue
            }

            // 처음에는 기준값만 수집. 감지 후 100ms 이상 지난 CG·AX 표본이 모두 일치할 때 쓰기 허용.
            guard index > schedule.deadlines.startIndex else {
                lastTransientStage = .frameMismatch
                continue
            }
            return .ready(handle)
        }
        return .transient(lastTransientStage)
    }

    /// 복원 직전에 프로세스 시작 시각, CG 창 ID, 현재 프레임을 확인해 다른 프로세스나 사용자가 변경한 창 보호.
    nonisolated static func restoreOne(
        key: WindowLiftAvoidance.WindowKey,
        request: PendingRestoration,
        reader: AXWindowReader,
        liveWindowKeys: Set<WindowLiftAvoidance.WindowKey>?,
        animated: Bool,
        trace: Bool
    ) async -> WindowLiftAvoidance.RestoreOutcome {
        if let expected = request.processStart {
            guard let current = ProcessLiveness.startTime(pid: key.pid),
                current.tv_sec == expected.tv_sec,
                current.tv_usec == expected.tv_usec
            else {
                return .handled
            }
        }
        if liveWindowKeys?.contains(key) == false { return .handled }
        let frames = request.frames
        var applied = await frames.generalWrite?.appliedFrame
        let unverified = await frames.generalWrite?.unverifiedFrame
        if frames.kind == .general, applied == nil, unverified == nil { return .handled }

        let mouseDownCount =
            frames.kind == .general
            ? CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) : nil
        guard
            let handle = reader.captureHandle(
                forPID: key.pid,
                cgWindowID: key.cgWindowID,
                messagingTimeout: axMessagingTimeout
            ),
            let currentAXFrame = reader.frame(
                of: handle.element,
                messagingTimeout: axMessagingTimeout
            )
        else {
            // 권한이나 AX 응답 문제로 읽을 수 없으면 현재 프레임을 유지하고 재시도 대상으로 반환.
            return .unreachable
        }

        if let unverified, applied == nil {
            guard WindowLiftAvoidance.generalWindowCanRestore(current: currentAXFrame, applied: unverified) else {
                return .handled
            }
            applied = currentAXFrame
            await MainActor.run {
                frames.generalWrite?.appliedFrame = currentAXFrame
                frames.generalWrite?.unverifiedFrame = nil
            }
        }

        if let applied {
            guard WindowLiftAvoidance.generalWindowCanRestore(current: currentAXFrame, applied: applied) else {
                return .handled
            }
            guard !CGEventSource.buttonState(.combinedSessionState, button: .left),
                CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown) == mouseDownCount
            else { return .waitingForMouseRelease }
            guard !Task.isCancelled else { return .unreachable }
            let result = reader.setSize(
                frames.nativeQuartz.size,
                for: handle.element,
                messagingTimeout: axMessagingTimeout,
                verificationTolerance: 0.5,
                onlyIfCurrentMatches: applied,
                preWriteCheck: {
                    !Task.isCancelled
                        && !CGEventSource.buttonState(.combinedSessionState, button: .left)
                        && CGEventSource.counterForEventType(.combinedSessionState, eventType: .leftMouseDown)
                            == mouseDownCount
                }
            )
            switch result {
            case .success, .failure(reason: .initialFrameMismatch, rollback: _):
                return .handled
            case let .failure(reason: .verificationMismatch(_, actual), rollback: _):
                // 적용된 프레임이 남은 경우에만 다시 복원. 다른 크기로 바뀐 창은 앱이나 사용자의 변경으로 처리.
                return WindowLiftAvoidance.generalWindowCanRestore(current: actual, applied: applied)
                    ? .unreachable : .handled
            case .failure:
                return .unreachable
            }
        }

        let userFrame = request.userFrame
        let target = userFrame ?? frames.nativeQuartz
        var progress: WindowLiftAvoidance.FrameRestoreProgress
        if var checkpoint = await request.progress {
            guard checkpoint.observe(currentAXFrame) else { return .handled }
            progress = checkpoint
        } else {
            let current = WindowLiftAvoidance.appKitFrame(
                fromQuartz: currentAXFrame,
                primaryScreenHeight: frames.primaryScreenHeight
            )
            if !WindowLiftAvoidance.framesMatch(currentAXFrame, target),
                WindowLiftAvoidance.frameClassification(
                    of: current,
                    nativeFrame: frames.nativeAppKit,
                    targetFrame: frames.targetAppKit
                ) == .external
            {
                return .handled
            }
            progress = .init(from: currentAXFrame, to: target)
        }

        let outcome = await progress.restore(animated: userFrame != nil && animated) { frame, expected in
            switch reader.setFrame(
                frame,
                for: handle.element,
                messagingTimeout: axMessagingTimeout,
                verificationTolerance: WindowLiftAvoidance.verificationTolerance,
                onlyIfCurrentMatches: expected
            ) {
            case let .success(actual):
                return .applied(actual)
            case let .failure(.initialFrameMismatch(_, actual), _):
                return .notWritten(current: actual)
            case let .failure(.verificationMismatch(_, actual), _):
                return .unverified(current: actual)
            case .failure(.writeFailed, _), .failure(.verificationUnavailable, _):
                return .unverified(current: nil)
            case .failure:
                return .notWritten(current: nil)
            }
        }
        let finished = progress
        await MainActor.run { request.progress = finished }
        if trace, userFrame != nil {
            restoreLogger.info(
                "lift user zoom restore pid=\(key.pid, privacy: .public) wid=\(key.cgWindowID, privacy: .public) reached=\(finished.reachedTarget, privacy: .public) outcome=\(String(describing: outcome), privacy: .public)"
            )
        }
        return outcome
    }
}
