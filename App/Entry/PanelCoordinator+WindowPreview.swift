import AppKit
import Combine

extension PanelCoordinator {
    var allowsWindowHover: Bool {
        panelsAreVisible && !isSuspendedForPermissionLoss && !startMenu.isOpen && dragController.draggingPayload == nil
            && !visibilityState.autoHideInhibitors.contains(.taskbarMenuOpen)
    }

    func observeWindowPreviewTarget() {
        guard windowPreviewSnapshotObservation == nil else { return }
        windowPreviewSnapshotObservation = runtime.$snapshot.dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.previewSession.revalidate() }
    }

    func isWindowPreviewCurrent(_ request: WindowTitleTooltipRequest) -> Bool {
        guard allowsWindowHover, settingsStore.windowPreviewsEnabled, let target = request.previewTarget,
            runtime.isPreviewTargetCurrent(target)
        else { return false }
        // 열린 미리보기로 포인터를 옮겨도 같은 창의 캡처를 계속 허용.
        if windowPreviewPanel?.isVisible == true, windowTitleTooltipRequest?.previewTarget == target { return true }
        let point = NSEvent.mouseLocation
        return request.anchorVisibleRect.contains(point) && dockPanel?.frame.contains(point) == true
    }

    func presentWindowPreview(
        _ request: WindowTitleTooltipRequest,
        image: CGImage?,
        groupImages: [WindowPreviewTarget: CGImage] = [:],
        panel: WindowPreviewPanel?,
        validation: WindowPreviewSession.TargetValidation
    ) {
        guard let target = request.previewTarget, let screen = currentScreen,
            validation == .verified || isWindowPreviewCurrent(request)
        else {
            dismissWindowTitleTooltip()
            return
        }
        windowTitleTooltipRequest = request
        guard let panel, settingsStore.windowPreviewsEnabled else {
            windowPreviewPanel?.dismiss()
            windowPreviewPanel = nil
            presentWindowTitleTooltip(request)
            return
        }
        let wasVisible = panel.isVisible
        if !wasVisible || windowPreviewPanel !== panel { onAccessoryWillOpen?(self, .tooltip) }
        if windowTitleTooltipPanel?.isVisible == true { windowTitleTooltipPanel?.orderOut(nil) }
        windowPreviewPanel = panel
        panel.present(
            target: target,
            image: image,
            windowSize: request.windowSize,
            pointerInPanel: previewSession.pointerInPanel,
            icon: NSRunningApplication(processIdentifier: target.pid)?.icon,
            title: request.previewTitle ?? request.title,
            anchorVisibleRect: request.anchorVisibleRect,
            on: screen,
            level: max(.floating, dockPanel?.level ?? .floating),
            theme: settingsStore.theme,
            usesGlass: settingsStore.usesGlassBackground,
            groupMembers: request.groupMembers,
            layout: settingsStore.windowPreviewLayout,
            groupImages: groupImages,
            onOpenMember: { [weak self] in self?.performWindowPreviewAction(.activate, target: $0) },
            onCloseMember: { [weak self] in self?.performWindowPreviewAction(.close, target: $0) },
            onSelectMember: { [weak self] member in
                guard let self, let current = self.windowTitleTooltipRequest, current.previewTarget == target,
                    let selected = current.selecting(member), self.runtime.isPreviewTargetCurrent(member)
                else { return }
                self.windowTitleTooltipRequest = selected
                self.previewSession.enter(
                    selected,
                    surfaceID: self.stripSurfaceID,
                    scale: screen.backingScaleFactor,
                    fromGroupPanel: true
                )
            },
            onOpen: { [weak self] in self?.performWindowPreviewAction(.activate, target: target) },
            onClose: { [weak self] in self?.performWindowPreviewAction(.close, target: target) },
            onHover: { [weak self] inside in
                guard let self, self.windowTitleTooltipRequest?.previewTarget == target else { return }
                if inside {
                    self.previewSession.enterPanel(surfaceID: self.stripSurfaceID)
                } else if request.anchorVisibleRect.contains(NSEvent.mouseLocation) {
                    self.previewSession.enter(request, surfaceID: self.stripSurfaceID, scale: screen.backingScaleFactor)
                } else {
                    self.previewSession.exitPanel(surfaceID: self.stripSurfaceID)
                }
            }
        )
        if panel.isVisible {
            if !wasVisible { pinOverlappingPanelIfNeeded(panel) }
            startWindowTitleTooltipWatchdog()
        } else {
            if image != nil {
                previewSession.fallbackIfCurrent(surfaceID: stripSurfaceID, target: target)
            } else {
                presentWindowTitleTooltip(request)
            }
        }
    }

    private func performWindowPreviewAction(_ action: WindowPreviewAction, target: WindowPreviewTarget) {
        guard let request = windowTitleTooltipRequest,
            request.previewTarget == target || request.groupMembers.contains(where: { $0.target == target }),
            windowPreviewPanel?.isVisible == true,
            allowsWindowHover, settingsStore.windowPreviewsEnabled,
            runtime.isPreviewTargetCurrent(target)
        else { return }
        // 패널을 닫은 뒤에도 클릭한 창에 요청 전달. 실행 직전에 런타임에서 대상 재검증.
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        Task { @MainActor [runtime] in _ = await runtime.performPreviewAction(action, target: target) }
    }

    func clearWindowPreviewPresentation() {
        windowPreviewSnapshotObservation = nil
        windowPreviewPanel?.dismiss()
        windowPreviewPanel = nil
        clearTextTooltip()
    }
}
