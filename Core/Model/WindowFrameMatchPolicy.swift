import CoreGraphics
import Foundation

struct WindowFrameMatchPolicy {
    static let tolerance: CGFloat = 24

    /// 위치와 크기 네 항목이 각각 허용 오차 이내인지 판정.
    static func areClose(
        _ lhs: CGRect,
        _ rhs: CGRect,
        tolerance: CGFloat = Self.tolerance
    ) -> Bool {
        abs(lhs.origin.x - rhs.origin.x) <= tolerance
            && abs(lhs.origin.y - rhs.origin.y) <= tolerance
            && abs(lhs.width - rhs.width) <= tolerance
            && abs(lhs.height - rhs.height) <= tolerance
    }

    /// 후보 간 위치·크기 차이의 합으로 가까운 창부터 정렬.
    static func score(_ lhs: CGRect, _ rhs: CGRect) -> Int {
        let xDifference = abs(lhs.origin.x - rhs.origin.x)
        let yDifference = abs(lhs.origin.y - rhs.origin.y)
        let widthDifference = abs(lhs.width - rhs.width)
        let heightDifference = abs(lhs.height - rhs.height)
        return Int(xDifference + yDifference + widthDifference + heightDifference)
    }

    /// 좌표와 크기를 정수 단위로 반올림해 창 매칭용 문자열 생성.
    static func signature(for bounds: CGRect?) -> String {
        guard let bounds else { return "no-frame" }
        return
            "\(Int(bounds.origin.x.rounded())):\(Int(bounds.origin.y.rounded())):\(Int(bounds.width.rounded())):\(Int(bounds.height.rounded()))"
    }
}
