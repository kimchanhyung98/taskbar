import AppKit
import Combine
import SwiftUI

/// 모든 레이아웃 입력은 한 세션을 공유하고, 종료된 드래그의 콜백은 토큰으로 구분.
@MainActor
final class TaskbarLayoutSession {
    /// 설정 창이 있는 화면, 포인터 화면, 첫 패널 순으로 편집 중 깨울 바를 선택.
    static func wakeUnitIndex(screenFrames: [CGRect?], settingsScreen: CGRect?, pointer: CGPoint) -> Int? {
        if screenFrames.count == 1 { return 0 }
        if let settingsScreen, let index = screenFrames.firstIndex(where: { $0 == settingsScreen }) { return index }
        return screenFrames.firstIndex(where: { $0?.contains(pointer) == true })
            ?? (screenFrames.isEmpty ? nil : 0)
    }

    struct Session: Equatable {
        let token: UInt64
        let kind: TaskbarLayoutKind
    }

    private(set) var active: Session?
    private var nextToken: UInt64 = 0
    var prepare: (TaskbarLayoutKind) -> Void = { _ in }
    var commit: () -> Void = {}
    var release: (TaskbarLayoutKind) -> Void = { _ in }

    /// 이전 드래그를 끝내고 새 토큰을 발급한 뒤 애니메이션 없이 배치 준비.
    @discardableResult
    func begin(_ kind: TaskbarLayoutKind) -> UInt64 {
        end()
        nextToken += 1
        active = Session(token: nextToken, kind: kind)
        withoutAnimations { prepare(kind) }
        return nextToken
    }

    func accepts(_ token: UInt64, kind: TaskbarLayoutKind) -> Bool {
        active == Session(token: token, kind: kind)
    }

    /// 단일 설정 변경도 드래그와 같은 준비·적용·해제 경로를 사용.
    func change(_ kind: TaskbarLayoutKind, mutation: () -> Void) {
        let isShort = active?.kind != kind
        if isShort { begin(kind) }
        withoutAnimations {
            mutation()
            commit()
        }
        if isShort { end() }
    }

    /// 이전 드래그에서 늦게 도착한 종료 요청은 무시하고 마지막 위치를 적용한 뒤 억제 해제.
    func end(token: UInt64? = nil) {
        guard let session = active, token == nil || token == session.token else { return }
        withoutAnimations { commit() }
        active = nil
        withoutAnimations { release(session.kind) }
    }

    private func withoutAnimations(_ body: () -> Void) {
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction, body)
    }
}

/// 콘텐츠를 별도 컨테이너에 넣어 호스팅 뷰가 패널의 크기를 자동 변경하지 않도록 처리.
@MainActor
final class ManualPanelHost {
    let contentView: NSView

    /// 패널의 콘텐츠 크기에 맞춘 컨테이너 아래에 실제 뷰를 배치해 창 크기와 측정 분리.
    init(contentView: NSView, in panel: NSPanel) {
        self.contentView = contentView

        let initialSize =
            panel.contentView?.bounds.size
            ?? panel.contentRect(forFrameRect: panel.frame).size
        let container = NSView(frame: NSRect(origin: .zero, size: initialSize))
        panel.contentView = container

        contentView.frame = container.bounds
        contentView.autoresizingMask = [.width, .height]
        container.addSubview(contentView)
    }

    var fittingSize: NSSize { contentView.fittingSize }

    /// 변경 알림 직후에는 호스팅 뷰의 fittingSize가 이전 값일 수 있어 실측 전에 배치 갱신.
    func layoutContent() {
        contentView.needsLayout = true
        contentView.layoutSubtreeIfNeeded()
    }
}

/// 패널 생성과 Space 복구가 같은 컬렉션 동작을 사용해야 함.
enum PanelCollectionBehavior {
    static let standard: NSWindow.CollectionBehavior =
        [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
}

/// 화면 경계가 맞닿아도 AppKit이 인접 화면의 사용 영역으로 옮기지 않도록 함.
class NonConstrainingPanel: NSPanel {
    /// 위아래로 맞닿은 화면에서도 요청한 프레임을 그대로 반환.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }

    /// 창 관리 도구가 작업표시줄의 위치·크기를 다시 쓰지 않도록 두 AX 속성을 읽기 전용으로 보고.
    override func accessibilityIsAttributeSettable(_ attribute: NSAccessibility.Attribute) -> Bool {
        if attribute == .position || attribute == .size { return false }
        return super.accessibilityIsAttributeSettable(attribute)
    }

    /// 쓰기 가능 여부를 조회하지 않고 바로 요청한 AX 위치·크기 변경도 차단.
    override func accessibilitySetValue(_ value: Any?, forAttribute attribute: NSAccessibility.Attribute) {
        if attribute == .position || attribute == .size { return }
        super.accessibilitySetValue(value, forAttribute: attribute)
    }
}
