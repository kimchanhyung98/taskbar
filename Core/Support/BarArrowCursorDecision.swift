enum BarArrowCursorDecision: String {
    case allow
    case panelHidden
    case differentWindow
    case outsideContent
    case mouseButtonPressed
    case dragging
    case permissionSuspended

    /// 권한과 포인터 상태가 정상이고 실제 작업표시줄 콘텐츠 위에 있을 때만 화살표 커서 허용.
    static func evaluate(
        frontmostWindowNumber: Int,
        dockWindowNumber: Int?,
        panelVisible: Bool,
        pointInContent: Bool,
        pressedMouseButtons: Int,
        hasDraggingPayload: Bool,
        isSuspendedForPermissionLoss: Bool
    ) -> Self {
        guard panelVisible else { return .panelHidden }
        guard let dockWindowNumber, dockWindowNumber > 0,
            frontmostWindowNumber == dockWindowNumber
        else { return .differentWindow }
        guard pointInContent else { return .outsideContent }
        guard pressedMouseButtons == 0 else { return .mouseButtonPressed }
        guard !hasDraggingPayload else { return .dragging }
        guard !isSuspendedForPermissionLoss else { return .permissionSuspended }
        return .allow
    }
}
