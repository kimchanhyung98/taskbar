import AppKit
import SwiftUI

/// 개수 없는 알림은 작은 점으로, 그 밖의 Dock 배지는 제한된 폭의 문자열로 표시.
/// 원문은 부모 칩의 도움말과 접근성 값에 유지.
struct ChipBadgeView: View {
    let text: String
    let scale: CGFloat

    var body: some View {
        let isDot = text == "•"
        let pointSize = ChipPillMetrics.badgeFontSize * scale
        let systemFont = NSFont.systemFont(ofSize: pointSize, weight: .bold)
        let font =
            NSFont(
                descriptor: systemFont.fontDescriptor.withDesign(.rounded) ?? systemFont.fontDescriptor,
                size: pointSize
            ) ?? systemFont
        let padding = ChipPillMetrics.badgeHorizontalPadding * scale
        let height = (isDot ? ChipPillMetrics.badgeDotSize : ChipPillMetrics.badgeMinimumSize) * scale
        let width =
            isDot
            ? height
            : min(
                max(ceil((text as NSString).size(withAttributes: [.font: font]).width) + 2 * padding, height),
                ChipPillMetrics.badgeMaximumWidth * scale
            )
        Text(verbatim: isDot ? "" : text)
            .font(Font(font))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .truncationMode(.tail)
            .frame(
                width: width - 2 * padding,
                height: height
            )
            .clipped()
            .padding(.horizontal, padding)
            .background(
                Capsule().fill(Color(red: 1.0, green: 0.23, blue: 0.19))  // Apple 배지의 빨간색.
            )
            .overlay(
                Capsule().strokeBorder(.black.opacity(0.25), lineWidth: 0.5)
            )
            .fixedSize()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

extension View {
    /// 고정 앱과 작업 카드에서 아이콘의 오른쪽 위에 같은 배지 위치 적용.
    func chipBadge(_ text: String?, scale: CGFloat) -> some View {
        overlay(alignment: .topTrailing) {
            if let text {
                ChipBadgeView(text: text, scale: scale)
                    .offset(
                        x: (text == "•" ? 1 : ChipPillMetrics.badgeTrailingOffset) * scale,
                        y: (text == "•" ? -1 : ChipPillMetrics.badgeTopOffset) * scale
                    )
            }
        }
    }
}

struct ChipAttentionBackground: View {
    let phase: BadgeAttentionPhase?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let phase {
            Group {
                if case .pulsing(let startedAt) = phase, !reduceMotion {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                        fill(opacity: Self.pulseOpacity(elapsed: context.date.timeIntervalSince(startedAt)))
                    }
                } else {
                    fill(opacity: Self.heldOpacity)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private static let heldOpacity = 0.31

    static func pulseOpacity(elapsed: TimeInterval) -> Double {
        guard elapsed < BadgeAttentionPhase.pulseDuration else { return heldOpacity }
        let angle = 2 * Double.pi * max(0, elapsed) / BadgeAttentionPhase.pulsePeriod
        return 0.18 + 0.27 * (1 - cos(angle))
    }

    private func fill(opacity: Double) -> some View {
        let tint =
            colorScheme == .dark
            ? Color(red: 218 / 255, green: 153 / 255, blue: 94 / 255)
            : Color(red: 233 / 255, green: 157 / 255, blue: 86 / 255)
        return RoundedRectangle(cornerRadius: 3).inset(by: 1).fill(tint.opacity(opacity))
    }
}
