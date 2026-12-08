import AppKit
import SwiftUI

/// 상태 메뉴용 유리 아이콘의 뒤쪽 도형·반투명 앞면·흰색 세부 선 구성.
/// 24×24 격자의 벡터 경로로 1x·2x 화면의 선명도 유지.
struct MenuGlassGlyph {
    let back: @Sendable (inout Path) -> Void
    let front: @Sendable (inout Path) -> Void
    let detail: @Sendable (inout Path) -> Void

    /// 단일·다중 화면 모드 제목 앞에 표시하는 아이콘.
    static let displays = MenuGlassGlyph(
        back: {
            roundedRect(&$0, 10, 2.5, 12, 9, 2.2)
            roundedRect(&$0, 7.5, 16.5, 4, 4, 0.8)
            roundedRect(&$0, 5.5, 19.6, 8, 2, 1)
        },
        front: { roundedRect(&$0, 2, 7, 15, 10.5, 2.5) },
        detail: { _ in }
    )

    /// 단일 화면과 마우스를 나타내는 화면 추적 모드 아이콘. 작업 표시줄은 뒤쪽 도형.
    static let followMouse = MenuGlassGlyph(
        back: { roundedRect(&$0, 4, 14, 16, 6, 3) },
        front: { roundedRect(&$0, 2, 2.5, 20, 15, 2.8) },
        detail: {
            $0.move(to: CGPoint(x: 9, y: 5))
            $0.addLine(to: CGPoint(x: 9, y: 12.6))
            $0.addLine(to: CGPoint(x: 10.9, y: 10.9))
            $0.addLine(to: CGPoint(x: 12.3, y: 13.8))
            $0.addLine(to: CGPoint(x: 13.5, y: 13.2))
            $0.addLine(to: CGPoint(x: 12.1, y: 10.3))
            $0.addLine(to: CGPoint(x: 14.6, y: 10.1))
            $0.closeSubpath()
        }
    )

    static let pinnedScreen = MenuGlassGlyph(
        back: { roundedRect(&$0, 4, 14, 16, 6, 3) },
        front: { roundedRect(&$0, 2, 2.5, 20, 15, 2.8) },
        detail: {
            $0.addEllipse(in: CGRect(x: 9.8, y: 5, width: 4.4, height: 4.4))
            line(&$0, 12, 9.4, 12, 13)
        }
    )

    /// 두 화면 아래 이어진 막대로 동일한 작업 표시줄 표시.
    static let mirroredBars = MenuGlassGlyph(
        back: { roundedRect(&$0, 2.5, 11.5, 19, 7, 3) },
        front: {
            roundedRect(&$0, 1, 4, 9.5, 9, 2)
            roundedRect(&$0, 13.5, 4, 9.5, 9, 2)
        },
        detail: { _ in }
    )

    /// 화면별로 길이가 다른 막대로 독립된 작업 표시줄 표시.
    static let perDisplayBars = MenuGlassGlyph(
        back: {
            roundedRect(&$0, 2, 11.5, 8, 7, 3)
            roundedRect(&$0, 15.5, 11.5, 6, 7, 3)
        },
        front: {
            roundedRect(&$0, 1, 4, 9.5, 9, 2)
            roundedRect(&$0, 13.5, 4, 9.5, 9, 2)
        },
        detail: { _ in }
    )

    private static func roundedRect(
        _ path: inout Path,
        _ x: CGFloat,
        _ y: CGFloat,
        _ width: CGFloat,
        _ height: CGFloat,
        _ radius: CGFloat
    ) {
        path.addRoundedRect(
            in: CGRect(x: x, y: y, width: width, height: height),
            cornerSize: CGSize(width: radius, height: radius),
            style: .continuous
        )
    }

    private static func line(_ path: inout Path, _ x1: CGFloat, _ y1: CGFloat, _ x2: CGFloat, _ y2: CGFloat) {
        path.move(to: CGPoint(x: x1, y: y1))
        path.addLine(to: CGPoint(x: x2, y: y2))
    }
}

private struct GridShape: Shape {
    let build: @Sendable (inout Path) -> Void

    /// 24포인트 기준 경로를 요청한 사각형의 너비와 원점에 맞춰 변환.
    func path(in rect: CGRect) -> Path {
        var path = Path()
        build(&path)
        let scale = rect.width / 24
        return
            path
            .applying(CGAffineTransform(scaleX: scale, y: scale))
            .offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// 외형별로 확정한 색상과 다크 모드 상태를 받아 유리 아이콘 표시.
/// 동적 NSColor는 외형 변경 전후 같다고 비교될 수 있어 호출자가 색상 확정.
struct MenuGlassIconView: View {
    /// 시스템 강조색을 따르지 않는 고정 파란색.
    static let blue = NSColor(srgbRed: 32 / 255, green: 73 / 255, blue: 236 / 255, alpha: 1)
    /// 회색·검은색 배경에서도 앞면과 뒤쪽 도형을 구분하는 다크 모드 전용 밝은 파란색.
    static let darkGlassBlue = NSColor(srgbRed: 165 / 255, green: 192 / 255, blue: 1, alpha: 1)

    let glyph: MenuGlassGlyph
    let size: CGFloat
    let tint: Color
    /// 다크 모드에서만 사용하는 앞면 색상.
    let darkGlass: Color
    let isDark: Bool
    /// 강조된 메뉴 행에서 흰색 앞면과 뚫린 세부 선으로 선택 배경 노출.
    var onHighlight = false

    var body: some View {
        // 작은 다크 모드 아이콘은 흐림을 생략하여 두 레이어의 구분 유지.
        let isSimplified = isDark && size < 20
        let back = GridShape(build: glyph.back)
        let front = GridShape(build: glyph.front)
        let frontBox = front.path(in: CGRect(x: 0, y: 0, width: size, height: size)).boundingRect
        let frontCenter = UnitPoint(x: frontBox.midX / size, y: frontBox.midY / size)
        let melted = back.fill(tint)
            .scaleEffect(1.04, anchor: frontCenter)
            .offset(y: size * 0.015)
            .blur(radius: size * 0.065)
        ZStack {
            // 반투명 앞면 아래에 선명한 뒤쪽 테두리가 비치지 않도록 겹친 영역 제거.
            back.fill(tint)
                .mask(
                    ZStack {
                        Rectangle()
                        front.fill(Color.black).blendMode(.destinationOut)
                    }
                    .compositingGroup()
                )
            ZStack {
                // 작은 흐림과 확대·이동으로 뒤쪽 윤곽을 유지한 굴절 표현. 다크 모드 앞면은 더 밝게 표시.
                if onHighlight {
                    front.fill(Color.white.opacity(0.40))
                } else if isDark {
                    front.fill(darkGlass.opacity(0.72))
                } else {
                    front.fill(Color.white.opacity(0.88))
                    front.fill(tint.opacity(0.27))
                }
                if !isSimplified { melted }
            }
            .mask(front.fill(Color.white))
            GridShape(build: glyph.detail)
                .stroke(
                    Color.white,
                    style: StrokeStyle(lineWidth: size / (isSimplified ? 11 : 16), lineCap: .round, lineJoin: .round)
                )
                .blendMode(onHighlight ? .destinationOut : .normal)
        }
        .compositingGroup()
        .frame(width: size, height: size)
    }
}

extension MenuGlassIconView {
    /// 화면별 재확대 없이 쓸 1x·2x 비트맵 생성. ImageRenderer가 없는 macOS 12는 nil 반환.
    @MainActor
    func bitmapImage() -> NSImage? {
        guard #available(macOS 13, *) else { return nil }
        let image = NSImage(size: NSSize(width: size, height: size))
        for scale in [1.0, 2.0] {
            let renderer = ImageRenderer(content: self)
            renderer.scale = scale
            guard let cgImage = renderer.cgImage else { return nil }
            let rep = NSBitmapImageRep(cgImage: cgImage)
            rep.size = image.size
            image.addRepresentation(rep)
        }
        return image
    }
}
