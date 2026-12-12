import CoreGraphics
import Foundation

extension WindowLiftAvoidance {
    static let animationDuration: TimeInterval = 0.5
    /// 사용자가 최대화를 해제할 때의 보간 시간. 프레임별 AX 왕복 시간만큼 실제 소요 시간 증가 가능.
    static let userRestoreAnimationDuration: TimeInterval = 0.25
    static let animationFramesPerSecond: Double = 30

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

    // MARK: - 쓰기 실패 복구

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

    // MARK: - 복원 대기와 재시도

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
}
