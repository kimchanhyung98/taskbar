import SwiftUI

/// 실행 아이콘이 창 없는 앱의 결합 버튼으로 바뀌어도 테두리와 VoiceOver 안내를 유지.
struct ChipLaunchFeedback: ViewModifier {
    let isLaunching: Bool
    let badgeText: String?

    var accessibilityStatus: String {
        guard isLaunching else { return badgeText ?? "" }
        let message = String(localized: "Preparing to open")
        return badgeText.map { "\($0), \(message)" } ?? message
    }

    func body(content: Content) -> some View {
        content
            .overlay {
                if isLaunching {
                    RoundedRectangle(cornerRadius: 3)
                        .strokeBorder(Color.primary.opacity(0.4), lineWidth: 1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
            }
            .accessibilityValue(Text(verbatim: accessibilityStatus))
    }
}

enum ChipPressDecision {
    static let pressedScale: CGFloat = 0.93

    static let minimumHold: TimeInterval = 0.09

    /// 재정렬로 마우스 업 이벤트가 취소된 경우 눌림 상태를 해제하는 상한.
    static let maximumHold: TimeInterval = 1.0

    /// 짧은 클릭도 최소 눌림 시간을 채우도록 남은 유지 시간 계산.
    static func holdAfterRelease(pressedAt: TimeInterval?, releasedAt: TimeInterval) -> TimeInterval {
        guard let pressedAt, releasedAt >= pressedAt else { return minimumHold }
        return max(0, minimumHold - (releasedAt - pressedAt))
    }
}

enum ChipPressSwitches {
    static let pressDownEnabled = DebugSwitch.chipPressDown.isEnabled(in: ProcessInfo.processInfo.environment)
}

enum ChipPressAnimation {
    static let down = Animation.easeOut(duration: 0.08)

    static let up = Animation.spring(response: 0.22, dampingFraction: 0.5)
}

extension View {
    func chipPressScale(_ isPressed: Bool) -> some View {
        scaleEffect(isPressed ? ChipPressDecision.pressedScale : 1.0)
            .animation(isPressed ? ChipPressAnimation.down : ChipPressAnimation.up, value: isPressed)
    }

    /// 잠근 아이콘에서는 끌기 시작 후 원래 위치에 돌아와도 클릭이 발생하지 않게 함.
    @ViewBuilder
    func chipActivation(onTap: @escaping () -> Void, onDrag: (() -> NSItemProvider)?) -> some View {
        if let onDrag {
            self.onDrag(onDrag).onTapGesture(perform: onTap)
        } else {
            gesture(
                DragGesture(minimumDistance: 4).exclusively(before: TapGesture())
                    .onEnded { result in
                        if case .second = result { onTap() }
                    }
            )
        }
    }

    func chipPressGesture(
        isPressed: Binding<Bool>,
        onTap: @escaping () -> Void,
        onDrag: (() -> NSItemProvider)?
    ) -> some View {
        // 드래그와 클릭을 모두 전달하도록 드래그, 탭, 눌림 순서를 유지합니다.
        chipActivation(onTap: onTap, onDrag: onDrag)
            .modifier(ChipPressGestureModifier(isPressed: isPressed))
    }
}

private struct ChipPressGestureModifier: ViewModifier {
    @Binding var isPressed: Bool

    @State private var pressedAt: TimeInterval?
    @State private var releaseWork: DispatchWorkItem?
    @State private var watchdogWork: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        guard ChipPressSwitches.pressDownEnabled else { return }
                        beginPress()
                    }
                    .onEnded { _ in
                        if ChipPressSwitches.pressDownEnabled {
                            endPress()
                        } else {
                            firePulse()
                        }
                    }
            )
            .onDisappear {
                cancelPending()
                isPressed = false
            }
    }

    /// 첫 눌림만 기록하고 마우스 업 누락에 대비한 해제 예약.
    private func beginPress() {
        guard !isPressed else { return }
        cancelPending()
        pressedAt = ProcessInfo.processInfo.systemUptime
        isPressed = true
        scheduleWatchdog()
    }

    /// 최소 유지 시간을 채운 클릭은 즉시 해제하고 짧은 클릭은 지연 해제.
    private func endPress() {
        guard isPressed else { return }
        let hold = ChipPressDecision.holdAfterRelease(
            pressedAt: pressedAt,
            releasedAt: ProcessInfo.processInfo.systemUptime
        )
        if hold <= 0 {
            cancelPending()
            isPressed = false
        } else {
            scheduleRelease(after: hold)
        }
    }

    /// 누르는 중 피드백이 꺼진 경우 클릭 완료 시 짧은 눌림 표시.
    private func firePulse() {
        cancelPending()
        pressedAt = ProcessInfo.processInfo.systemUptime
        isPressed = true
        scheduleRelease(after: ChipPressDecision.minimumHold)
    }

    /// 이전 예약과 감시 작업을 취소하고 지정한 시간 뒤 눌림 해제.
    private func scheduleRelease(after delay: TimeInterval) {
        watchdogWork?.cancel()
        watchdogWork = nil
        releaseWork?.cancel()
        let work = DispatchWorkItem {
            releaseWork = nil
            isPressed = false
        }
        releaseWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 재정렬 등으로 종료 이벤트가 누락되어도 최대 유지 시간 뒤 해제.
    private func scheduleWatchdog() {
        watchdogWork?.cancel()
        let work = DispatchWorkItem {
            watchdogWork = nil
            isPressed = false
        }
        watchdogWork = work
        DispatchQueue.main.asyncAfter(
            deadline: .now() + ChipPressDecision.maximumHold,
            execute: work
        )
    }

    /// 새 입력 또는 뷰 제거 시 남은 해제 작업 취소.
    private func cancelPending() {
        releaseWork?.cancel()
        releaseWork = nil
        watchdogWork?.cancel()
        watchdogWork = nil
    }

}
