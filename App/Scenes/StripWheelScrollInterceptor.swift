import AppKit
import OSLog
import SwiftUI
import UniformTypeIdentifiers

// MARK: - 마우스 휠 가로 스크롤

struct WheelScrollInterceptorRepresentable: NSViewRepresentable {
    let wheelMultiplier: CGFloat

    func makeNSView(context: Context) -> WheelScrollInterceptorView {
        let view = WheelScrollInterceptorView()
        view.wheelMultiplier = wheelMultiplier
        return view
    }

    func updateNSView(_ nsView: WheelScrollInterceptorView, context: Context) {
        nsView.wheelMultiplier = wheelMultiplier
        nsView.resolveScrollViewIfNeeded()
    }
}

final class WheelScrollInterceptorView: NSView {
    private static let trace = DebugSwitch.stripWheelTrace.isEnabled(in: ProcessInfo.processInfo.environment)

    private weak var scrollView: NSScrollView?
    private var reportedMissingScrollView = false
    /// 단계형 휠 한 칸의 이동 배율. 연속 입력에는 적용하지 않음.
    var wheelMultiplier: CGFloat = 1

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: NSView.noIntrinsicMetric)
    }

    override func viewDidMoveToSuperview() {
        super.viewDidMoveToSuperview()
        resolveScrollViewIfNeeded()
    }

    override func layout() {
        super.layout()
        resolveScrollViewIfNeeded()
    }

    /// 가로 이동으로 바꿀 휠 입력만 가로 넘침이 있는 영역에서 점유.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard super.hitTest(point) != nil,
            let event = NSApp.currentEvent,
            event.type == .scrollWheel,
            StripWheelScroll.horizontalStep(for: Self.input(from: event), wheelMultiplier: wheelMultiplier) != nil,
            overflowExtent() > 0
        else {
            return nil
        }
        return self
    }

    /// 변환한 휠 이동량을 콘텐츠의 가로 범위로 제한하여 적용.
    override func scrollWheel(with event: NSEvent) {
        let input = Self.input(from: event)
        guard let delta = StripWheelScroll.horizontalStep(for: input, wheelMultiplier: wheelMultiplier),
            let scrollView = resolveScrollViewIfNeeded(),
            let documentView = scrollView.documentView
        else {
            super.scrollWheel(with: event)
            return
        }

        let clipView = scrollView.contentView
        let maxX = max(0, documentView.bounds.width - clipView.bounds.width)
        let currentX = clipView.bounds.origin.x
        let nextX = min(max(currentX + delta, 0), maxX)
        if Self.trace {
            print(
                "[stripwheel] precise=\(input.hasPreciseDeltas) dx=\(input.deltaX) dy=\(input.deltaY)"
                    + " inverted=\(input.isDirectionInverted) step=\(delta) x=\(currentX)->\(nextX) maxX=\(maxX)"
            )
        }
        guard maxX > 0, nextX != currentX else { return }

        clipView.scroll(to: NSPoint(x: nextX, y: clipView.bounds.origin.y))
        scrollView.reflectScrolledClipView(clipView)
    }

    private static func input(from event: NSEvent) -> StripWheelScroll.Input {
        StripWheelScroll.Input(
            deltaX: event.scrollingDeltaX,
            deltaY: event.scrollingDeltaY,
            hasPreciseDeltas: event.hasPreciseScrollingDeltas,
            isDirectionInverted: event.isDirectionInvertedFromDevice
        )
    }

    private func overflowExtent() -> CGFloat {
        guard let scrollView = resolveScrollViewIfNeeded(),
            let documentView = scrollView.documentView
        else {
            reportMissingScrollViewOnce()
            return 0
        }
        return max(0, documentView.bounds.width - scrollView.contentView.bounds.width)
    }

    /// 연결 실패 로그를 뷰당 한 번만 기록.
    private func reportMissingScrollViewOnce() {
        guard !reportedMissingScrollView else { return }
        reportedMissingScrollView = true
        print(
            "[stripwheel] NSScrollView를 찾을 수 없어 작업표시줄을 가로로 스크롤할 수 없습니다."
                + " SwiftUI의 ScrollView가 NSScrollView를 사용하지 않을 수 있습니다."
        )
    }

    /// 캐시된 스크롤 뷰가 현재 영역을 덮지 않으면 상위 계층에서 다시 탐색.
    @discardableResult
    func resolveScrollViewIfNeeded() -> NSScrollView? {
        if let scrollView, coversWheelArea(scrollView) {
            return scrollView
        }

        var ancestor = superview
        while let candidate = ancestor {
            if let found = findScrollView(in: candidate) {
                scrollView = found
                return found
            }
            ancestor = candidate.superview
        }
        scrollView = nil
        return nil
    }

    /// 인접한 고정 앱과 작업 목록을 각각 해당 위치의 스크롤 뷰에 연결.
    private func coversWheelArea(_ scroll: NSScrollView) -> Bool {
        guard let window, scroll.window === window, !bounds.isEmpty else { return false }
        let center = convert(CGPoint(x: bounds.midX, y: bounds.midY), to: scroll)
        return scroll.bounds.contains(center)
    }

    /// 인터셉터 자신을 제외하고 현재 휠 영역에 대응하는 하위 스크롤 뷰 탐색.
    private func findScrollView(in root: NSView) -> NSScrollView? {
        guard root !== self else { return nil }
        if let scrollView = root as? NSScrollView, coversWheelArea(scrollView) {
            return scrollView
        }
        for subview in root.subviews {
            if let found = findScrollView(in: subview) {
                return found
            }
        }
        return nil
    }
}

extension View {
    /// 지원되는 OS에서는 초기 스크롤 위치를 왼쪽으로 고정.
    @ViewBuilder
    func compatLeadingScrollAnchor() -> some View {
        if #available(macOS 14.0, *) {
            self.defaultScrollAnchor(.leading)
        } else {
            self
        }
    }
}
