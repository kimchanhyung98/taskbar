import AppKit
import SwiftUI

struct WindowChipTitleLabel: View {
    let title: String
    let fontSize: CGFloat
    let width: CGFloat
    let color: Color

    var body: some View {
        Text(verbatim: title)
            .font(Font(WindowTitleTextMetrics.font(size: fontSize)))
            .foregroundColor(color)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(width: width, alignment: .leading)
    }
}

enum WindowTitleTextMetrics {
    static func font(size: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: size, weight: .medium)
    }

    /// 제목을 숨겼거나 실제 글자 폭이 슬롯을 넘는 경우에만 전체 제목 요청.
    static func needsTooltip(visibleTitle: String?, fontSize: CGFloat, availableWidth: CGFloat) -> Bool {
        guard let visibleTitle else { return true }
        return (visibleTitle as NSString).size(withAttributes: [.font: font(size: fontSize)]).width > availableWidth
    }
}

enum ChipPillMetrics {
    static let chipHeight: CGFloat = 30
    static let horizontalPadding: CGFloat = 6
    static let iconSlot: CGFloat = 20
    static let iconSpacing: CGFloat = 12
    static let cardWidth: CGFloat = 36
    static let bareIconSlot: CGFloat = iconSlot
    static let badgeFontSize: CGFloat = 9
    static let badgeMinimumSize: CGFloat = 12
    static let badgeDotSize: CGFloat = 7
    static let badgeMaximumWidth: CGFloat = 20
    static let badgeHorizontalPadding: CGFloat = 2
    static let badgeTrailingOffset: CGFloat = 5
    static let badgeTopOffset: CGFloat = -3

    static func slotWidth(showsTitle: Bool, scale: CGFloat, sizing: ChipLabelSizing) -> CGFloat {
        showsTitle ? sizing.width.points : cardWidth * scale
    }

    /// 전체 슬롯에서 아이콘·간격·양쪽 여백을 제외한 제목 너비 계산.
    static func labelWidth(scale: CGFloat, sizing: ChipLabelSizing) -> CGFloat {
        max(0, sizing.width.points - (2 * horizontalPadding + iconSlot + iconSpacing) * scale)
    }
}

struct WindowPreviewTarget: Hashable, Sendable {
    let slotID: String
    let actionWindowID: String
    let cgWindowID: CGWindowID?
    let pid: Int32

    enum CloseAction {
        case closeWindow
        case quitApp

        var label: String {
            switch self {
            case .closeWindow: return String(localized: "Close Window")
            case .quitApp: return String(localized: "Quit App")
            }
        }
    }

    /// 실제 창은 닫기, 창 없는 앱 카드는 앱 종료. Finder와 Taskbar에는 종료 버튼 숨김.
    var closeAction: CloseAction? {
        guard actionWindowID.hasPrefix("app-") else { return .closeWindow }
        let identifier = String(actionWindowID.dropFirst("app-".count))
        guard actionWindowID == slotID, cgWindowID == nil, pid > 0,
            !identifier.isEmpty, !FinderTaskbarPolicy.isFinder(identifier),
            !TaskbarIdentity.isAppBundleID(identifier), pid != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        return .quitApp
    }
}

extension WindowPreviewTarget {
    /// 현재 슬롯의 조작 대상을 선택하며, 앱 대표 항목은 이미지 없이 표시.
    init?(item: StripItem) {
        guard item.pid > 0 else { return nil }
        slotID = item.id
        actionWindowID = item.actionWindowID
        cgWindowID =
            item.isAppLevelFallback || item.actionWindowID.hasPrefix("app-") || item.cgWindowID == 0
            ? nil : item.cgWindowID
        pid = item.pid
    }

    /// 탭 전환·창 교체 뒤에는 이전 이미지와 동작 대상의 일치를 인정하지 않음.
    func isCurrent(in snapshot: DockSnapshot) -> Bool {
        let members = StripItem.members(ofSlotID: slotID, in: snapshot)
        guard !members.isEmpty else { return false }
        return WindowPreviewTarget(item: StripItem(members: members)) == self
    }

    func closeWindowIDs(in snapshot: DockSnapshot) -> [String] {
        let members = StripItem.members(ofSlotID: slotID, in: snapshot)
        guard !members.isEmpty else { return [] }
        let item = StripItem(members: members)
        guard WindowPreviewTarget(item: item) == self, item.canClose else { return [] }
        return item.memberWindowIDs
    }
}

struct WindowPreviewMember: Equatable {
    let target: WindowPreviewTarget
    let title: String
    var isMinimizedOrHidden = false
    var windowSize: CGSize?
}

struct WindowTitleTooltipRequest: Equatable {
    let chipID: String
    let title: String
    let anchorVisibleRect: CGRect
    var previewTarget: WindowPreviewTarget? = nil
    var previewTitle: String? = nil
    var groupMembers: [WindowPreviewMember] = []
    var isMinimizedOrHidden = false
    var windowSize: CGSize?

    func selecting(_ target: WindowPreviewTarget?) -> Self? {
        guard let target, let member = groupMembers.first(where: { $0.target == target }) else { return nil }
        var request = self
        request.previewTarget = target
        request.previewTitle = member.title
        request.isMinimizedOrHidden = member.isMinimizedOrHidden
        request.windowSize = member.windowSize
        return request
    }

    func retainingSelection(from previous: Self?) -> Self {
        guard let previous, previous.chipID == chipID else { return self }
        return selecting(previous.previewTarget) ?? self
    }

    /// 열린 미리보기의 제목·위치는 계속 전달하고, 텍스트 말풍선이 필요한 카드에 포인터가 있을 때만 글자 폭을 측정.
    static func candidate(
        item: StripItem,
        title: String,
        previewTitle: String,
        anchorVisibleRect: CGRect,
        isHovered: Bool,
        previewsEnabled: Bool,
        groupMembers: [StripItem] = [],
        appName: String? = nil,
        needsTextTooltip: () -> Bool
    ) -> Self? {
        guard !anchorVisibleRect.isEmpty else { return nil }
        let target = previewsEnabled ? WindowPreviewTarget(item: item) : nil
        guard target != nil || (isHovered && needsTextTooltip()) else { return nil }
        let members: [WindowPreviewMember] =
            target == nil || groupMembers.count < 2
            ? []
            : groupMembers.compactMap {
                guard let member = WindowPreviewTarget(item: $0) else { return nil }
                return WindowPreviewMember(
                    target: member,
                    title: WindowDisplayTitle.resolve(
                        rawTitle: $0.isAppLevelFallback ? nil : $0.title,
                        fallbackName: appName ?? $0.bundleIdentifier ?? $0.appID
                    ),
                    isMinimizedOrHidden: $0.isMinimizedOrHidden,
                    windowSize: $0.bounds?.size
                )
            }
        return Self(
            chipID: item.id,
            title: title,
            anchorVisibleRect: anchorVisibleRect,
            previewTarget: target,
            previewTitle: target == nil ? nil : previewTitle,
            groupMembers: members,
            isMinimizedOrHidden: target?.cgWindowID != nil && item.isMinimizedOrHidden,
            windowSize: target?.cgWindowID == nil ? nil : item.bounds?.size
        )
    }
}

enum WindowTitleTooltipEvent: Equatable {
    case update(WindowTitleTooltipRequest)
    case refreshPreview(WindowTitleTooltipRequest)
    case exit(chipID: String)
    case removed(chipID: String)
}

struct WindowTitleTooltipStyle: Equatable {
    let height: CGFloat
    let cornerRadius: CGFloat
    let horizontalPadding: CGFloat
    let fontSize: CGFloat
    let tailWidth: CGFloat
    let tailHeight: CGFloat
    let tailShoulderDepth: CGFloat
    let tailShoulderHalfWidth: CGFloat
    let tailTipDepth: CGFloat
    let tailTipHalfWidth: CGFloat
    let tipGap: CGFloat
    let maximumWidth: CGFloat

    private init() {
        height = 26
        cornerRadius = height / 2
        horizontalPadding = 13
        fontSize = 14
        tailWidth = 23
        tailHeight = 6.5
        tailShoulderDepth = 1.6
        tailShoulderHalfWidth = 6.6
        tailTipDepth = 5.6
        tailTipHalfWidth = 1.9
        tipGap = 6.5
        maximumWidth = 360
    }

    static let native = WindowTitleTooltipStyle()
}

struct WindowTitleTooltipShape: InsettableShape {
    let style: WindowTitleTooltipStyle
    var insetAmount: CGFloat = 0

    func inset(by amount: CGFloat) -> Self {
        var copy = self
        copy.insetAmount += amount
        return copy
    }

    /// 안쪽 여백을 반영한 둥근 본체와 아래쪽 꼬리를 하나의 닫힌 경로로 구성.
    func path(in outerRect: CGRect) -> Path {
        let rect = outerRect.insetBy(dx: insetAmount, dy: insetAmount)
        let tail = style.tailHeight
        let body = CGRect(
            x: rect.minX,
            y: rect.minY,
            width: rect.width,
            height: max(0, rect.height - tail)
        )
        let radius = min(style.cornerRadius, body.height / 2)
        let halfTail = min(style.tailWidth, body.width) / 2
        let centerX = body.midX

        var path = Path()
        path.move(to: CGPoint(x: body.maxX - radius, y: body.maxY))
        path.addArc(
            center: CGPoint(x: body.maxX - radius, y: body.maxY - radius),
            radius: radius,
            startAngle: .degrees(90),
            endAngle: .degrees(0),
            clockwise: true
        )
        path.addArc(
            center: CGPoint(x: body.maxX - radius, y: body.minY + radius),
            radius: radius,
            startAngle: .degrees(0),
            endAngle: .degrees(-90),
            clockwise: true
        )
        path.addArc(
            center: CGPoint(x: body.minX + radius, y: body.minY + radius),
            radius: radius,
            startAngle: .degrees(-90),
            endAngle: .degrees(-180),
            clockwise: true
        )
        path.addArc(
            center: CGPoint(x: body.minX + radius, y: body.maxY - radius),
            radius: radius,
            startAngle: .degrees(-180),
            endAngle: .degrees(-270),
            clockwise: true
        )
        let base = body.maxY
        let shoulderY = base + style.tailShoulderDepth
        let shoulderX = style.tailShoulderHalfWidth
        let tipY = base + style.tailTipDepth
        let tipX = style.tailTipHalfWidth
        let capControlY = 2 * (base + tail) - tipY

        path.addLine(to: CGPoint(x: centerX - halfTail, y: base))
        path.addQuadCurve(
            to: CGPoint(x: centerX - shoulderX, y: shoulderY),
            control: CGPoint(x: centerX - halfTail * 0.83, y: base + tail * 0.05)
        )
        path.addLine(to: CGPoint(x: centerX - tipX, y: tipY))
        path.addQuadCurve(
            to: CGPoint(x: centerX + tipX, y: tipY),
            control: CGPoint(x: centerX, y: capControlY)
        )
        path.addLine(to: CGPoint(x: centerX + shoulderX, y: shoulderY))
        path.addQuadCurve(
            to: CGPoint(x: centerX + halfTail, y: base),
            control: CGPoint(x: centerX + halfTail * 0.83, y: base + tail * 0.05)
        )
        path.closeSubpath()
        return path
    }
}

struct WindowTitleTooltipView: View {
    let title: String
    let style: WindowTitleTooltipStyle
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let theme = DockThemeTokens.resolved(for: colorScheme)
        let shape = WindowTitleTooltipShape(style: style)
        let size = UnsmoothedLabel.size(of: title, fontSize: style.fontSize, maximumWidth: style.maximumWidth)
        return Group {
            if colorScheme == .dark {
                UnsmoothedLabel(title: title, fontSize: style.fontSize, tint: theme.tooltipText)
            } else {
                Text(verbatim: title)
                    .font(.system(size: style.fontSize))
                    .foregroundColor(theme.tooltipText.color)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .leading)
        .padding(.vertical, 3)
        .frame(minHeight: style.height)
        .padding(.horizontal, style.horizontalPadding)
        .padding(.bottom, style.tailHeight)
        .background(shape.fill(Color(white: theme.tooltipPlateWhite).opacity(theme.tooltipPlateOpacity)))
        .overlay(shape.strokeBorder(theme.tooltipRim.color, lineWidth: 0.5))
        .dockShadow(theme.tooltipShadow)
        .padding(PanelGeometry.windowTitleTooltipShadowPadding)
    }
}

private struct UnsmoothedLabel: NSViewRepresentable {
    let title: String
    let fontSize: CGFloat
    let tint: DockTint

    private static func font(_ size: CGFloat) -> NSFont { .systemFont(ofSize: size, weight: .regular) }

    /// 최대 너비에서 줄바꿈한 전체 제목의 렌더링 크기 계산.
    static func size(of title: String, fontSize: CGFloat, maximumWidth: CGFloat) -> CGSize {
        let attributes: [NSAttributedString.Key: Any] = [.font: font(fontSize)]
        let width = min(ceil((title as NSString).size(withAttributes: attributes).width), maximumWidth)
        let bounds = (title as NSString).boundingRect(
            with: CGSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attributes
        )
        return CGSize(width: width, height: ceil(bounds.height))
    }

    func makeNSView(context: Context) -> UnsmoothedLabelView {
        let view = UnsmoothedLabelView()
        apply(to: view)
        return view
    }

    func updateNSView(_ view: UnsmoothedLabelView, context: Context) { apply(to: view) }

    /// 현재 제목·서체·확정된 색상을 AppKit 문자열에 반영.
    private func apply(to view: UnsmoothedLabelView) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byWordWrapping
        let colour = NSColor(white: tint.base == .white ? 1 : 0, alpha: tint.opacity)
        view.set(
            NSAttributedString(
                string: title,
                attributes: [
                    .font: Self.font(fontSize),
                    .foregroundColor: colour,
                    .paragraphStyle: paragraph,
                ]
            )
        )
    }
}

final class UnsmoothedLabelView: NSView {
    private var text = NSAttributedString()

    override var isFlipped: Bool { true }

    func set(_ text: NSAttributedString) {
        guard text != self.text else { return }
        self.text = text
        needsDisplay = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// 다크 모드에서 글자가 두꺼워 보이지 않도록 폰트 스무딩 없이 렌더링.
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setShouldSmoothFonts(false)
        text.draw(with: bounds, options: [.usesLineFragmentOrigin, .usesFontLeading])
    }
}
