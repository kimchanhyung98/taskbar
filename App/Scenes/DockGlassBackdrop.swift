import SwiftUI

struct TaskbarBackdrop: View {
    let transparency: Double
    var usesGlass = true
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let theme = DockThemeTokens.resolved(for: colorScheme)
        let opacity = reduceTransparency ? 1 : DockThemeTokens.barOpacity(transparency: transparency)
        // 투명 패널의 배경도 클릭을 받아 시작 버튼 모서리 입력이 뒤쪽 창으로 넘어가는 현상 방지.
        Rectangle()
            .fill(Color(white: theme.backgroundWhite).opacity(opacity))
            .background {
                if usesGlass && opacity < 1 {
                    GlassBackdrop().allowsHitTesting(false)
                }
            }
    }
}

private struct GlassBackdrop: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .menu
        view.blendingMode = .behindWindow
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}
