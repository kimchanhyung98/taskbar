import CoreGraphics
import Foundation

/// 작업을 다른 화면으로 옮길 때 원본 화면 내 창 위치를 Quartz 좌표계에서 대상 화면으로 변환.
enum WindowDisplayMove {
    enum Result: Sendable {
        case cancelled
        case landed(CGRect)
        case unavailable
        case failed(previous: String?)
    }

    /// 메뉴 막대·Dock·작업표시줄 뒤를 포함해 어느 화면에든 일부가 걸쳐 있으면 위치 유지.
    static func recoveryFrame(window: CGRect, table: WindowDisplayAttribution.Table) -> CGRect? {
        guard WindowLiftAvoidance.isValid(frame: window),
            table.displays.allSatisfy({
                WindowLiftAvoidance.isValid(frame: $0.cgFrame) && window.intersection($0.cgFrame).isEmpty
            }),
            let target = table.displays.first(where: { $0.uuid == table.primaryUUID }) ?? table.displays.first,
            WindowLiftAvoidance.isValid(frame: target.visibleCGFrame)
        else { return nil }
        // 화면보다 큰 창도 크기는 유지하고 왼쪽 위에서 제목 막대에 접근할 수 있게 배치.
        let centered = targetFrame(window: window, from: nil, to: target)
        return CGRect(origin: centered.origin, size: window.size)
    }

    /// AX에서 읽은 프레임으로 원본 화면을 정하고, 위치 쓰기가 일부만 적용되면 크기와 위치 복원을 시도.
    static func perform(
        window: CGRect,
        previousDisplayUUID: String?,
        target: WindowDisplayAttribution.Display,
        table: WindowDisplayAttribution.Table,
        readFrame: () -> CGRect?,
        setFrame: (CGRect) -> CGRect?
    ) -> Result {
        let sourceUUID = WindowDisplayAttribution.displayUUID(for: window, table: table) ?? previousDisplayUUID
        let source = table.displays.first { $0.uuid == sourceUUID }
        let frame = targetFrame(window: window, from: source, to: target)
        guard !Task.isCancelled else { return .cancelled }
        if let actual = setFrame(frame) ?? readFrame(),
            landedOnTarget(actual: actual, target: target.uuid, table: table)
        {
            return .landed(actual)
        }
        // 쓰기 도중 취소되더라도 다음 요청이 부분 적용된 프레임에서 시작하지 않도록 복원.
        _ = setFrame(window)
        return .failed(previous: sourceUUID)
    }

    /// 사용 가능 영역의 왼쪽 위 기준 오프셋을 보존하고, 원본 화면을 모르면 대상 영역 가운데 배치.
    static func targetFrame(
        window: CGRect,
        from source: WindowDisplayAttribution.Display?,
        to target: WindowDisplayAttribution.Display
    ) -> CGRect {
        let area = target.visibleCGFrame
        let width = min(window.width, area.width)
        let height = min(window.height, area.height)
        var origin: CGPoint
        if let source {
            let offset = CGPoint(
                x: window.minX - source.visibleCGFrame.minX,
                y: window.minY - source.visibleCGFrame.minY
            )
            origin = CGPoint(x: area.minX + offset.x, y: area.minY + offset.y)
        } else {
            origin = CGPoint(x: area.midX - width / 2, y: area.midY - height / 2)
        }
        origin.x = min(max(origin.x, area.minX), area.maxX - width)
        origin.y = min(max(origin.y, area.minY), area.maxY - height)
        // 반 픽셀에서 크기가 1pt 늘어나지 않도록 원점만 반올림.
        return CGRect(x: origin.x.rounded(), y: origin.y.rounded(), width: width, height: height)
    }

    /// AppKit이 이동 요청 좌표를 조정할 수 있으므로 다시 읽은 창의 소속 화면으로 성공 여부 판정.
    static func landedOnTarget(actual: CGRect, target: String, table: WindowDisplayAttribution.Table) -> Bool {
        WindowDisplayAttribution.displayUUID(for: actual, table: table) == target
    }
}

/// 같은 창의 AX 쓰기와 복원이 끝나야 다음 이동을 시작하고, 가장 최근 요청만 화면 귀속에 반영.
@MainActor
final class WindowDisplayMoveQueue {
    private var pending: [CGWindowID: (id: UUID, task: Task<Void, Never>)] = [:]

    func hasPendingMove(windowID: CGWindowID) -> Bool {
        pending[windowID] != nil
    }

    func submit<Result: Sendable>(
        windowID: CGWindowID,
        perform: @escaping @Sendable () async -> Result,
        apply: @escaping @MainActor (Result) -> Void
    ) {
        let id = UUID()
        let previous = pending[windowID]?.task
        previous?.cancel()
        let task = Task.detached(priority: .userInitiated) {
            // 취소된 요청도 이미 시작한 AX 쓰기가 끝날 때까지 기다려 다음 쓰기와 겹치지 않게 함.
            await previous?.value
            let result = Task.isCancelled ? nil : await perform()
            await MainActor.run {
                guard self.pending[windowID]?.id == id else { return }
                self.pending.removeValue(forKey: windowID)
                if let result, !Task.isCancelled { apply(result) }
            }
        }
        pending[windowID] = (id, task)
    }

    func cancelAll() {
        for move in pending.values { move.task.cancel() }
    }
}
