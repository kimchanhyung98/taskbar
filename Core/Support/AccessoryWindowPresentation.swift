import CoreGraphics

enum AccessoryWindowPresentation {
    /// 처음에는 선호 화면 가운데에 배치하고, 이후에는 제목 막대 접근과 창 크기를 점검.
    static func repairedFrame(
        windowFrame: CGRect,
        titlebarHeight: CGFloat,
        visibleFrames: [CGRect],
        preferredVisibleFrame: CGRect?,
        isFirstPresentation: Bool
    ) -> CGRect? {
        guard !visibleFrames.isEmpty else { return nil }
        let target = targetFrame(
            windowFrame: windowFrame,
            visibleFrames: visibleFrames,
            preferredVisibleFrame: preferredVisibleFrame,
            preferExplicit: isFirstPresentation
        )

        let size = CGSize(
            width: min(windowFrame.width, target.width),
            height: min(windowFrame.height, target.height)
        )
        if isFirstPresentation {
            return centeredFrame(size: size, in: target)
        }

        let titlebar = CGRect(
            x: windowFrame.minX,
            y: windowFrame.maxY - max(1, titlebarHeight),
            width: windowFrame.width,
            height: max(1, titlebarHeight)
        )
        // 제목 막대를 실제로 잡을 폭이 있고 필요한 높이(최대 16pt)가 보이면 기존 위치 유지.
        let minimumReachableHeight = min(max(1, titlebarHeight), 16)
        let titlebarReachable = visibleFrames.contains {
            let overlap = titlebar.intersection($0)
            return overlap.width > 0 && overlap.height >= minimumReachableHeight
        }
        let intersectsAnyScreen = visibleFrames.contains { windowFrame.intersects($0) }
        let fitsTarget = windowFrame.width <= target.width && windowFrame.height <= target.height
        if titlebarReachable && intersectsAnyScreen && fitsTarget { return nil }

        return clampedFrame(origin: windowFrame.origin, size: size, in: target)
    }

    /// 첫 표시의 명시적 선호 화면, 최대 겹침 면적, 선호 화면, 첫 화면 순으로 선택.
    private static func targetFrame(
        windowFrame: CGRect,
        visibleFrames: [CGRect],
        preferredVisibleFrame: CGRect?,
        preferExplicit: Bool
    ) -> CGRect {
        if preferExplicit, let preferredVisibleFrame,
            visibleFrames.contains(preferredVisibleFrame)
        {
            return preferredVisibleFrame
        }
        let best = visibleFrames.max {
            intersectionArea(windowFrame, $0) < intersectionArea(windowFrame, $1)
        }
        if let best, intersectionArea(windowFrame, best) > 0 { return best }
        if let preferredVisibleFrame, visibleFrames.contains(preferredVisibleFrame) {
            return preferredVisibleFrame
        }
        return visibleFrames[0]
    }

    /// 두 화면 영역이 만나지 않으면 겹침 면적은 0.
    private static func intersectionArea(_ lhs: CGRect, _ rhs: CGRect) -> CGFloat {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull else { return 0 }
        return intersection.width * intersection.height
    }

    private static func centeredFrame(size: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(
            x: bounds.midX - size.width / 2,
            y: bounds.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    /// 창 전체를 대상 표시 영역 안에 넣으며 원래 위치에서 필요한 만큼만 이동.
    private static func clampedFrame(origin: CGPoint, size: CGSize, in bounds: CGRect) -> CGRect {
        CGRect(
            x: min(max(origin.x, bounds.minX), bounds.maxX - size.width),
            y: min(max(origin.y, bounds.minY), bounds.maxY - size.height),
            width: size.width,
            height: size.height
        )
    }
}
