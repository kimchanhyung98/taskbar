import AppKit
import QuartzCore
import SwiftUI

extension PanelCoordinator {
    /// 표시 가능한 작업 위에서만 제목을 열고 다른 항목에서 늦게 도착한 이탈 이벤트는 무시.
    func handleWindowTitleTooltipEvent(_ event: WindowTitleTooltipEvent) {
        switch event {
        case let .update(request):
            let request = request.retainingSelection(from: windowTitleTooltipRequest)
            guard allowsWindowHover else { return }
            if windowTitleTooltipSuppressedChipID == request.chipID { return }
            windowTitleTooltipSuppressedChipID = nil
            cancelWindowTitleTooltipLinger()

            HoverTrace.hover(chipID: request.chipID, entered: true)
            if request.previewTarget != nil, settingsStore.windowPreviewsEnabled, let screen = currentScreen {
                if windowTitleTooltipRequest?.previewTarget == nil { clearTextTooltip() }
                previewSession.enter(request, surfaceID: stripSurfaceID, scale: screen.backingScaleFactor)
                if previewSession.isActive(surfaceID: stripSurfaceID) {
                    windowTitleTooltipRequest = request
                    installWindowTitleTooltipMouseMonitors()
                    observeWindowPreviewTarget()
                }
                return
            }
            previewSession.dismiss(surfaceID: stripSurfaceID)
            windowTitleTooltipRequest = request
            installWindowTitleTooltipMouseMonitors()
            presentWindowTitleTooltip(request)

        case let .refreshPreview(request):
            let request = request.retainingSelection(from: windowTitleTooltipRequest)
            guard windowTitleTooltipRequest?.chipID == request.chipID,
                previewSession.isActive(surfaceID: stripSurfaceID)
            else { return }
            previewSession.refreshMetadata(request, surfaceID: stripSurfaceID)
            if previewSession.isActive(surfaceID: stripSurfaceID) { windowTitleTooltipRequest = request }

        case let .removed(chipID):
            if windowTitleTooltipSuppressedChipID == chipID { windowTitleTooltipSuppressedChipID = nil }
            if windowTitleTooltipRequest?.chipID == chipID { dismissWindowTitleTooltip() }

        case let .exit(chipID):
            HoverTrace.hover(chipID: chipID, entered: false)
            if windowTitleTooltipSuppressedChipID == chipID {
                windowTitleTooltipSuppressedChipID = nil
            }
            guard windowTitleTooltipRequest?.chipID == chipID else { return }
            if previewSession.isActive(surfaceID: stripSurfaceID) {
                previewSession.exit(chipID: chipID, surfaceID: stripSurfaceID)
                return
            }
            // 인접 작업으로 이동하면 이미 표시한 패널을 짧게 유지해 깜박임 방지.
            if isPointInsideTaskbarPanels(NSEvent.mouseLocation) {
                scheduleWindowTitleTooltipLinger()
            } else {
                dismissWindowTitleTooltip()
            }
        }
    }

    /// 같은 바의 인접 항목으로 이동할 때 깜박이지 않도록 닫기를 90ms 유예.
    private func scheduleWindowTitleTooltipLinger() {
        cancelWindowTitleTooltipLinger()
        let timer = Timer(timeInterval: 0.09, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.windowTitleTooltipLingerTimer = nil
                self.dismissWindowTitleTooltip()
            }
        }
        windowTitleTooltipLingerTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func cancelWindowTitleTooltipLinger() {
        windowTitleTooltipLingerTimer?.invalidate()
        windowTitleTooltipLingerTimer = nil
    }

    /// 마우스 이탈 알림을 놓쳐도 포인터가 바나 원래 작업 영역 밖이면 툴팁을 닫음.
    func startWindowTitleTooltipWatchdog() {
        guard windowTitleTooltipWatchdog == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let panel = self.windowPreviewPanel, panel.isVisible, let request = self.windowTitleTooltipRequest {
                    let point = NSEvent.mouseLocation
                    if panel.frame.contains(point) {
                        self.previewSession.enterPanel(surfaceID: self.stripSurfaceID)
                    } else if !request.anchorVisibleRect.contains(point) {
                        self.previewSession.exit(chipID: request.chipID, surfaceID: self.stripSurfaceID)
                        self.previewSession.exitPanel(surfaceID: self.stripSurfaceID)
                    }
                    return
                }
                guard self.windowTitleTooltipPanel?.isVisible == true,
                    let request = self.windowTitleTooltipRequest
                else {
                    self.stopWindowTitleTooltipWatchdog()
                    return
                }
                let point = NSEvent.mouseLocation
                guard !self.isPointInsideTaskbarPanels(point) || !request.anchorVisibleRect.contains(point) else {
                    return
                }
                self.dismissWindowTitleTooltip()
            }
        }
        windowTitleTooltipWatchdog = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func isPointInsideTaskbarPanels(_ point: CGPoint) -> Bool {
        dockPanel?.frame.contains(point) == true
    }

    private func stopWindowTitleTooltipWatchdog() {
        windowTitleTooltipWatchdog?.invalidate()
        windowTitleTooltipWatchdog = nil
    }

    /// 포인터가 여전히 작업 위에 있으면 패널과 호스팅 뷰를 재사용해 내용과 위치 갱신.
    func presentWindowTitleTooltip(_ request: WindowTitleTooltipRequest) {
        let point = NSEvent.mouseLocation
        guard let screen = currentScreen, request.anchorVisibleRect.contains(point),
            self.isPointInsideTaskbarPanels(point)
        else {
            dismissWindowTitleTooltip()
            return
        }
        onAccessoryWillOpen?(self, .tooltip)
        let traceStart = CACurrentMediaTime()
        let traceCold = windowTitleTooltipPanel?.isVisible != true
        defer {
            HoverTrace.present(
                chipID: request.chipID,
                cold: traceCold,
                elapsed: CACurrentMediaTime() - traceStart
            )
        }
        let panel: NSPanel
        if let existing = windowTitleTooltipPanel {
            panel = existing
        } else {
            let created = makeFloatingPanel(contentRect: .zero)
            configurePanel(created, backgroundColor: .clear, appliesLevelOverride: false)
            created.isReleasedWhenClosed = false
            created.ignoresMouseEvents = true
            windowTitleTooltipPanel = created
            panel = created
        }

        let style = WindowTitleTooltipStyle.native
        let contentHost: ManualPanelHost
        if let hosting = windowTitleTooltipHosting, let existingHost = windowTitleTooltipHost {
            hosting.rootView = WindowTitleTooltipView(title: request.title, style: style)
            contentHost = existingHost
        } else {
            let hosting = NSHostingView(rootView: WindowTitleTooltipView(title: request.title, style: style))
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor
            contentHost = ManualPanelHost(contentView: hosting, in: panel)
            windowTitleTooltipHosting = hosting
            windowTitleTooltipHost = contentHost
        }
        contentHost.layoutContent()
        panel.layoutIfNeeded()
        let size = contentHost.fittingSize
        guard size.width > 0, size.height > 0 else { return }

        let target = PanelGeometry.windowTitleTooltipTargetFrame(
            anchorVisibleRect: request.anchorVisibleRect,
            size: size,
            tipGap: style.tipGap,
            on: Self.screenGeometry(screen)
        )
        panel.setFrame(target, display: true)

        panel.alphaValue = 1
        panel.level = max(.floating, dockPanel?.level ?? .floating)
        if !panel.isVisible { panel.orderFrontRegardless() }
        pinOverlappingPanelIfNeeded(panel)
        startWindowTitleTooltipWatchdog()
    }

    /// 다른 창·앱에서 클릭해도 제목을 닫을 수 있도록 로컬·전역 이벤트를 함께 관찰.
    private func installWindowTitleTooltipMouseMonitors() {
        guard windowTitleTooltipLocalMonitor == nil, windowTitleTooltipGlobalMonitor == nil else { return }
        var mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        if windowTitleTooltipRequest?.previewTarget != nil { mask.insert(.keyDown) }
        windowTitleTooltipLocalMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if event.type == .keyDown && event.keyCode != 53 { return event }
            if event.type == .leftMouseDown, let panel = self?.windowPreviewPanel, event.window === panel {
                return event
            }
            self?.dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
            return event
        }
        windowTitleTooltipGlobalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            if event.type == .keyDown && event.keyCode != 53 { return }
            self?.dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        }
    }

    /// 클릭으로 닫힌 작업은 포인터가 나갔다 돌아오기 전까지 툴팁 재표시를 억제.
    func dismissWindowTitleTooltip(suppressCurrentUntilExit: Bool = false) {
        if suppressCurrentUntilExit, let request = windowTitleTooltipRequest,
            request.previewTarget == nil || request.anchorVisibleRect.contains(NSEvent.mouseLocation)
        {
            windowTitleTooltipSuppressedChipID = request.chipID
        }
        previewSession.dismiss(surfaceID: stripSurfaceID)
        clearWindowPreviewPresentation()
    }

    func clearTextTooltip() {
        cancelWindowTitleTooltipLinger()
        stopWindowTitleTooltipWatchdog()
        windowTitleTooltipRequest = nil
        if let monitor = windowTitleTooltipLocalMonitor {
            NSEvent.removeMonitor(monitor)
            windowTitleTooltipLocalMonitor = nil
        }
        if let monitor = windowTitleTooltipGlobalMonitor {
            NSEvent.removeMonitor(monitor)
            windowTitleTooltipGlobalMonitor = nil
        }
        windowTitleTooltipPanel?.alphaValue = 0
        windowTitleTooltipPanel?.orderOut(nil)
    }
}
