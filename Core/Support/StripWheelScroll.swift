import CoreGraphics

/// 가로 작업표시줄에서 세로 휠·트랙패드 입력을 가로 이동량으로 변환.
enum StripWheelScroll {
    /// 단계형 휠 한 칸의 이동 거리(pt).
    static let wheelSpeed: CGFloat = 56
    /// 빠른 단계형 휠에서 한 번에 이동하는 최대 거리(pt).
    static let maxStep: CGFloat = 120

    /// 장치별 스크롤 방향을 포함해 이벤트에서 읽은 값.
    struct Input: Equatable {
        var deltaX: CGFloat
        var deltaY: CGFloat
        /// 트랙패드·Magic Mouse·부드러운 휠의 연속 이동량 여부.
        var hasPreciseDeltas: Bool
        /// 시스템의 자연스러운 스크롤 적용 여부를 이벤트에서 장치별로 확인.
        var isDirectionInverted: Bool

        init(deltaX: CGFloat, deltaY: CGFloat, hasPreciseDeltas: Bool, isDirectionInverted: Bool) {
            self.deltaX = deltaX
            self.deltaY = deltaY
            self.hasPreciseDeltas = hasPreciseDeltas
            self.isDirectionInverted = isDirectionInverted
        }
    }

    /// 가로 이동 거리(pt)를 반환. 양수는 뒤쪽으로 이동하며 nil은 기본 스크롤에 위임.
    /// `wheelMultiplier`는 단계형 휠 한 칸의 이동 거리에만 곱하며 이벤트당 상한과 연속 입력은 바꾸지 않음.
    static func horizontalStep(for input: Input, wheelMultiplier: CGFloat = 1) -> CGFloat? {
        guard input.deltaY != 0 else { return nil }
        // 가로 이동이 우세하거나 두 축이 같으면 관성과 탄성을 기본 스크롤에 위임.
        guard abs(input.deltaY) > abs(input.deltaX) else { return nil }

        let sign: CGFloat = input.isDirectionInverted ? -1 : 1
        if input.hasPreciseDeltas {
            // 연속 입력은 이미 포인트 단위이므로 관성 이동까지 배율이나 상한 없이 반영.
            let step = sign * input.deltaY
            return step == 0 ? nil : step
        }
        let raw = sign * input.deltaY * wheelSpeed * wheelMultiplier
        let step = min(max(raw, -maxStep), maxStep)
        return step == 0 ? nil : step
    }
}
