import CoreGraphics

struct WindowLabelWidth: Equatable, Codable {
    static let minimum: CGFloat = 100
    static let maximum: CGFloat = 260
    static let `default` = WindowLabelWidth(points: 171)
    let points: CGFloat

    /// 유한한 레이블 너비는 정수 포인트로 반올림해 범위 안으로 제한. 그 밖의 값은 기본 너비 사용.
    init(clamping raw: CGFloat) {
        points = raw.isFinite ? min(max(raw.rounded(), Self.minimum), Self.maximum) : Self.default.points
    }

    private init(points: CGFloat) { self.points = points }

}

struct ChipLabelSizing: Equatable {
    let width: WindowLabelWidth
    static let `default` = ChipLabelSizing(width: .default)
}

enum TaskbarLayoutKind: Equatable {
    case height, labelWidth
}

/// 바 높이의 저장 단위는 1pt. 기존 숫자·단계 값 모두 같은 범위로 제한.
struct DockPanelHeight: Equatable, Codable {
    static let minimum: CGFloat = 24
    static let maximum: CGFloat = 48

    static let native = DockPanelHeight(validated: 30)
    static let `default` = native

    let points: CGFloat

    /// 유한한 값은 정수 포인트로 반올림 후 범위 제한. 그 밖의 값은 기본 높이 사용.
    init(clamping raw: CGFloat) {
        guard raw.isFinite else {
            self = .default
            return
        }
        self.init(validated: min(max(raw.rounded(), Self.minimum), Self.maximum))
    }

    private init(validated points: CGFloat) {
        self.points = points
    }

    /// 기본 높이에서는 1인 작업표시줄 구성 요소의 공통 배율.
    var scale: CGFloat { points / Self.native.points }

    /// 이전 버전의 네 가지 높이 설정을 포인트 단위로 변환.
    static func migratingLegacyTier(rawValue: String) -> DockPanelHeight? {
        switch rawValue {
        case "small": return DockPanelHeight(clamping: 46)
        case "medium": return DockPanelHeight(clamping: 54)
        case "large": return DockPanelHeight(clamping: 62)
        case "extraLarge": return DockPanelHeight(clamping: 70)
        default: return nil
        }
    }

}

struct PanelScreenGeometry: Equatable {
    var frame: CGRect
    var visibleFrame: CGRect
    var safeAreaTop: CGFloat

    /// 메뉴 막대와 노치를 모두 피하는 팝업 상한.
    var topUsableY: CGFloat {
        min(visibleFrame.maxY, frame.maxY - safeAreaTop)
    }
}

enum WindowPreviewGeometry {
    static let padding: CGFloat = 4
    static let headerHeight: CGFloat = 28
    static let pagerHeight: CGFloat = 28
    static let maximumWidth = WindowPreviewCapture.maximumSide + 2 * padding
    private static let minimumWidth: CGFloat = 160
    private static let minimumHeight: CGFloat = 64

    /// 이미지가 도착하기 전에는 관측한 창 크기로 제목과 버튼 위치를 미리 결정.
    static func cardSize(image: CGImage?, windowSize: CGSize?) -> CGSize {
        guard let size = image.map({ CGSize(width: $0.width, height: $0.height) }) ?? windowSize,
            size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0
        else { return CGSize(width: maximumWidth, height: 192) }
        let side = max(size.width, size.height)
        let width = (size.width / side * WindowPreviewCapture.maximumSide).rounded()
        let height = (size.height / side * WindowPreviewCapture.maximumSide).rounded()
        return CGSize(
            width: max(minimumWidth, width + 2 * padding),
            height: max(minimumHeight, headerHeight + height + padding)
        )
    }

    static func rowWidth(_ sizes: [CGSize]) -> CGFloat {
        sizes.reduce(0) { $0 + $1.width } + CGFloat(sizes.count - 1) * padding
    }

    static func panelFrame(
        sizes: [CGSize],
        pageSize: Int,
        hasPager: Bool,
        anchor: CGRect,
        on screen: PanelScreenGeometry
    ) -> CGRect? {
        let bounds = screen.visibleFrame.insetBy(dx: PanelGeometry.windowTitleTooltipScreenMargin, dy: 0)
        let anchor = anchor.intersection(screen.frame)
        let bottom = max(anchor.maxY + padding, bounds.minY)
        let footer = hasPager ? pagerHeight : 0
        let height = min((sizes.map(\.height).max() ?? 0) + footer, screen.topUsableY - bottom)
        // 가장자리에서도 이전·다음 버튼은 페이지별 카드 너비와 관계없이 같은 중심을 사용.
        let pageWidth = CGFloat(pageSize) * (maximumWidth + padding) - padding
        let reserved = min(bounds.width, hasPager ? pageWidth : rowWidth(sizes))
        let width = hasPager && pageSize == 1 ? min(reserved, rowWidth(sizes)) : reserved
        guard !anchor.isEmpty, width >= (hasPager ? minimumWidth : 100), height >= minimumHeight + footer else {
            return nil
        }
        let center = min(max(anchor.midX, bounds.minX + reserved / 2), bounds.maxX - reserved / 2)
        return CGRect(x: center - width / 2, y: bottom, width: width, height: height)
    }
}

enum PanelGeometry {
    static let windowTitleTooltipScreenMargin: CGFloat = 8
    static let windowTitleTooltipShadowPadding: CGFloat = 8

    /// 패널 중심을 포함한 화면을 우선 선택. 교차하는 화면도 없으면 현재 연결된 활성 화면이나 첫 화면 사용.
    static func screen<Screen: Equatable>(
        forPanel panel: CGRect,
        screens: [Screen],
        activeScreen: @autoclosure () -> Screen?,
        frame: (Screen) -> CGRect
    ) -> Screen? {
        let center = CGPoint(x: panel.midX, y: panel.midY)
        if let screen = screens.first(where: { frame($0).contains(center) }) { return screen }
        if let screen = screens.first(where: { !frame($0).intersection(panel).isEmpty }) { return screen }
        if let active = activeScreen(), let screen = screens.first(where: { $0 == active }) { return screen }
        return screens.first
    }

    /// 그림자 여백을 제외한 말풍선을 작업 항목 중앙에 맞추고 화면 좌우와 메뉴 막대 안으로 제한.
    static func windowTitleTooltipTargetFrame(
        anchorVisibleRect: CGRect,
        size: CGSize,
        tipGap: CGFloat,
        on screen: PanelScreenGeometry
    ) -> CGRect {
        let inset = windowTitleTooltipShadowPadding
        let visibleWidth = max(0, size.width - 2 * inset)
        let visibleHeight = max(0, size.height - 2 * inset)
        let minVisibleX = screen.frame.minX + windowTitleTooltipScreenMargin
        let maxVisibleX = screen.frame.maxX - windowTitleTooltipScreenMargin - visibleWidth
        let desiredVisibleX = anchorVisibleRect.midX - visibleWidth / 2
        let visibleX = min(max(desiredVisibleX, minVisibleX), maxVisibleX)
        let desiredVisibleY = anchorVisibleRect.maxY + tipGap
        let maxVisibleY = screen.topUsableY - visibleHeight
        let visibleY = min(desiredVisibleY, maxVisibleY)

        return CGRect(
            x: visibleX - inset,
            y: visibleY - inset,
            width: size.width,
            height: size.height
        )
    }

    /// 메뉴 막대와 시스템 Dock의 예약 영역에 관계없이 물리 화면의 전체 폭과 아래쪽 원점 사용.
    static func dockTargetFrame(on screen: PanelScreenGeometry, height: DockPanelHeight = .default) -> CGRect {
        CGRect(origin: screen.frame.origin, size: CGSize(width: screen.frame.width, height: height.points))
    }
}
