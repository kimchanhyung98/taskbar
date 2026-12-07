import CoreGraphics

enum StripContextMenuZone {
    /// 작업표시줄 안에서 어느 작업 항목에도 속하지 않는 영역만 배경 메뉴에 전달.
    static func claims(point: CGPoint, chipFrames: [CGRect], bounds: CGRect) -> Bool {
        bounds.contains(point) && !chipFrames.contains(where: { $0.contains(point) })
    }
}
