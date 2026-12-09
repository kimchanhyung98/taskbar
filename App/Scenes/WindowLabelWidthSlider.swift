import AppKit
import SwiftUI

struct WindowLabelWidthSlider: NSViewRepresentable {
    let width: WindowLabelWidth
    let coordinator: SettingsCoordinator

    func makeNSView(context: Context) -> WindowLabelWidthSliderView {
        let slider = WindowLabelWidthSliderView()
        slider.beginEditing = { coordinator.beginWindowLabelWidthEditing() }
        slider.endEditing = { coordinator.endWindowLabelWidthEditing(token: $0) }
        slider.change = { coordinator.setWindowLabelWidth($0, token: $1) }
        slider.setAccessibilityLabel(String(localized: "Task width"))
        slider.controlSize = .small  // 설정창의 다른 SwiftUI 슬라이더와 같은 크기.
        return slider
    }

    func updateNSView(_ slider: WindowLabelWidthSliderView, context: Context) {
        slider.doubleValue = Double(width.points)
        slider.isEnabled = context.environment.isEnabled
    }

    /// 뷰 해체 전 편집 세션을 끝내고 설정 객체를 캡처한 클로저 해제.
    static func dismantleNSView(_ slider: WindowLabelWidthSliderView, coordinator: ()) {
        slider.finishEditing()
        slider.beginEditing = nil
        slider.endEditing = nil
        slider.change = nil
    }
}

final class WindowLabelWidthSliderView: NSSlider {
    var beginEditing: (() -> UInt64?)?
    var endEditing: ((UInt64?) -> Void)?
    var change: ((WindowLabelWidth, UInt64?) -> Void)?
    private var sessionToken: UInt64?
    private var trackingMouse = false

    init() {
        super.init(frame: .zero)
        cell = WindowLabelWidthSliderCell()
        minValue = Double(WindowLabelWidth.minimum)
        maxValue = Double(WindowLabelWidth.maximum)
        doubleValue = Double(WindowLabelWidth.default.points)
        isContinuous = true
        target = self
        action = #selector(valueChanged)
        setContentHuggingPriority(.defaultLow, for: .horizontal)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 손잡이 드래그 동안만 편집 세션을 유지하고 마우스 추적 종료 시 확정.
    override func mouseDown(with event: NSEvent) {
        trackingMouse = true
        let point = convert(event.locationInWindow, from: nil)
        if let cell = cell as? NSSliderCell, cell.knobRect(flipped: isFlipped).contains(point) {
            sessionToken = beginEditing?()
        }
        defer {
            trackingMouse = false
            finishEditing()
        }
        super.mouseDown(with: event)
    }

    /// 방향키는 1포인트씩 조정하고 다른 키는 NSSlider 기본 처리 사용.
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 125: doubleValue -= 1
        case 124, 126: doubleValue += 1
        default:
            super.keyDown(with: event)
            return
        }
        valueChanged()
    }

    @objc private func valueChanged() {
        // 트랙 클릭은 즉시 확정하고 이어진 드래그는 마우스 업까지 편집 세션 유지.
        if trackingMouse, sessionToken == nil, NSApp.currentEvent?.type == .leftMouseDragged {
            sessionToken = beginEditing?()
        }
        let width = WindowLabelWidth(clamping: CGFloat(doubleValue))
        doubleValue = Double(width.points)
        change?(width, sessionToken)
    }

    /// 활성 편집 토큰을 한 번만 종료하여 이전 세션의 후속 변경 차단.
    func finishEditing() {
        if let token = sessionToken { endEditing?(token) }
        sessionToken = nil
    }
}

private final class WindowLabelWidthSliderCell: NSSliderCell {
    /// 기본 작업 너비 위치에 복원 기준 눈금 표시.
    override func drawBar(inside rect: NSRect, flipped: Bool) {
        super.drawBar(inside: rect, flipped: flipped)
        let fraction =
            (WindowLabelWidth.default.points - WindowLabelWidth.minimum)
            / (WindowLabelWidth.maximum - WindowLabelWidth.minimum)
        let x = rect.minX + rect.width * fraction
        let marker = NSBezierPath()
        marker.move(to: NSPoint(x: x, y: flipped ? rect.maxY + 1 : rect.minY - 1))
        marker.line(to: NSPoint(x: x, y: flipped ? rect.maxY + 5 : rect.minY - 5))
        marker.lineWidth = 1
        NSColor.secondaryLabelColor.setStroke()
        marker.stroke()
    }
}
