import ApplicationServices
import CoreGraphics

// 전체 화면과 화면 귀속의 순수 판정. AX·AppKit 호출이나 로그 없이 여러 조회 경로에서 재사용.

/// 대상 화면에 대한 전체 화면·일반 창·다른 화면의 세 상태 판정.
/// 다른 화면의 포커스 창은 이 화면이 일반 데스크톱이라는 근거가 아니므로 Space 정보로 추가 확인.
enum FullscreenAXVerdict: Equatable {
    case fullscreen
    case windowed
    case notOnThisScreen
}

enum FullscreenWindowClassifier {
    static let frameTolerance: CGFloat = 8

    /// 단일 화면 조회용 Boolean 판정. 대상 화면의 전체 화면일 때만 true 반환.
    static func isFullscreen(
        role: String?,
        isAXFullscreen: Bool,
        windowFrame: CGRect?,
        windowLayer: Int?,
        screenCGFrame: CGRect
    ) -> Bool {
        classify(
            role: role,
            isAXFullscreen: isAXFullscreen,
            windowFrame: windowFrame,
            windowLayer: windowLayer,
            screenCGFrame: screenCGFrame
        ) == .fullscreen
    }

    /// 포커스 창의 CG 계층을 포함해 판정. nil은 미조회이며 기본값을 두지 않아 호출자의 생략 방지.
    static func classify(
        role: String?,
        isAXFullscreen: Bool,
        windowFrame: CGRect?,
        windowLayer: Int?,
        screenCGFrame: CGRect
    ) -> FullscreenAXVerdict {
        // Finder 데스크톱 같은 화면 크기 AXScrollArea를 전체 화면으로 오인하지 않도록 창 역할 확인.
        guard role == kAXWindowRole else { return .windowed }

        if isAXFullscreen {
            guard let wf = windowFrame else { return .fullscreen }
            // 분할 전체 화면의 좁은 창도 인정하도록 폭 대신 겹치는 면적으로 화면 귀속 판정.
            return mostlyBelongsToScreen(wf, screenCGFrame) ? .fullscreen : .notOnThisScreen
        }

        // AX 전체 화면 플래그가 없는 게임·웹 콘텐츠는 전체 화면과 프레임을 비교.
        if let wf = windowFrame {
            let t = frameTolerance
            if abs(wf.width - screenCGFrame.width) < t
                && abs(wf.height - screenCGFrame.height) < t
                && abs(wf.minX - screenCGFrame.minX) < t
                && abs(wf.minY - screenCGFrame.minY) < t
            {
                // 일반 계층 아래의 화면 크기 창은 배경화면·위젯으로 처리.
                // 계층을 읽지 못한 경우에는 테두리 없는 전체 화면의 숨김 동작 유지.
                if let windowLayer, windowLayer < 0 { return .windowed }
                return .fullscreen
            }
            return mostlyBelongsToScreen(wf, screenCGFrame) ? .windowed : .notOnThisScreen
        }

        return .windowed
    }

    /// 창 면적의 절반 이상이 대상 화면과 겹치면 해당 화면에 속한 것으로 판정.
    private static func mostlyBelongsToScreen(_ frame: CGRect, _ screen: CGRect) -> Bool {
        let frameArea = frame.width * frame.height
        guard frameArea > 0 else { return false }
        let overlap = frame.intersection(screen)
        guard !overlap.isNull, !overlap.isEmpty else { return false }
        return overlap.width * overlap.height >= frameArea * 0.5
    }
}
