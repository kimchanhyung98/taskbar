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
    static let globalDetectionInterval: TimeInterval = 0.2
    static let trackedSessionProbeInterval: TimeInterval = 0.05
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
        /// 보류한 최대화 창이 다른 화면에서 다시 최대화되면 이전 화면의 보류 사유와 관계없이 이 화면에서 조정 재개.
        func suppressionReleasesOnNewFrame(
            _ frame: CGRect,
            suppressedNative: CGRect,
            suppressedKind: Kind,
            userEra: Bool,
            modes: Modes
        ) -> Bool {
            let currentKind = liftKind(for: frame, modes: modes)
            if suppressedKind == .maximized, currentKind == .maximized, !mostlyBelongsToScreen(suppressedNative) {
                return true
            }
            guard userEra, modes.tiles || modes.general, let kind = currentKind else {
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

    static func isValid(frame: CGRect) -> Bool {
        frame.minX.isFinite
            && frame.minY.isFinite
            && frame.width.isFinite
            && frame.height.isFinite
            && frame.width > 0
            && frame.height > 0
    }
}
