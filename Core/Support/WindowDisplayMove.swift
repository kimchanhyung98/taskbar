import CoreGraphics
import Foundation

/// 작업을 다른 화면으로 옮길 때 원본 화면 내 창 위치를 Quartz 좌표계에서 대상 화면으로 변환.
enum WindowDisplayMove {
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
