import AppKit
import ApplicationServices
import Combine
import QuartzCore
import SwiftUI
import os

extension PanelCoordinator {
    /// 화면별·고정·주 화면 모드의 대상 화면 결정. 포인터 모드의 화면 이동은 하단 감지가 담당.
    func resolvedPlacementScreen() -> NSScreen? {
        unitPlacement.resolvedScreen(
            placement: settingsStore.taskbarScreenPlacement,
            screens: NSScreen.screens,
            uuid: DisplayIdentity.uuidString(for:)
        )
    }

    // 마우스 이동 관찰과 이벤트 빈도 제어는 모든 작업표시줄이 하나의 화면 관리자를 공유.

    func logScreenMap() {
        let screens = NSScreen.screens
        for (i, screen) in screens.enumerated() {
            let f = screen.frame
            let vf = screen.visibleFrame
            hoverLogger.info(
                "screen-map index=\(i, privacy: .public) name=\(screen.localizedName, privacy: .public) frame=(\(f.minX, privacy: .public),\(f.minY, privacy: .public),\(f.width, privacy: .public),\(f.height, privacy: .public)) visibleFrame=(\(vf.minX, privacy: .public),\(vf.minY, privacy: .public),\(vf.width, privacy: .public),\(vf.height, privacy: .public)) isMain=\(screen == NSScreen.main, privacy: .public) isScreens0=\(i == 0, privacy: .public)"
            )
        }
    }

    /// 포인터가 있는 화면과 하단 진입 여부에 따라 깨우기·화면 이동·유휴 숨김을 갱신.
    func pollMousePosition() {
        let mouse = NSEvent.mouseLocation
        let screens = NSScreen.screens

        var curScreenIdx: Int? = nil
        var curScreen: NSScreen? = nil
        for (i, s) in screens.enumerated() {
            if s.frame.contains(mouse) {
                curScreenIdx = i
                curScreen = s
                break
            }
        }

        let dyFromBottom: CGFloat
        let inHotZone: Bool
        if let s = curScreen {
            dyFromBottom = mouse.y - s.frame.minY
            inHotZone = dyFromBottom <= Self.hoverHotZone
        } else {
            dyFromBottom = -1
            inHotZone = false
        }

        handleBottomEdgeProbe(screen: curScreen, inHotZone: inHotZone)
        updateEdgeIdleTimerFromMouse()

        guard curScreenIdx != hoverLastScreenIndex || inHotZone != hoverLastInHotZone else { return }
        hoverLastScreenIndex = curScreenIdx
        hoverLastInHotZone = inHotZone

        if Self.hoverVerboseLogging {
            let panelScreenIdx =
                dockPanel.map { p -> String in
                    guard let ps = panelCurrentScreen(panel: p) else { return "?" }
                    return screens.firstIndex(of: ps).map { "\($0)" } ?? "?"
                } ?? "nil"
            if let s = curScreen, let idx = curScreenIdx {
                let f = s.frame
                let vf = s.visibleFrame
                hoverLogger.info(
                    "cursor screen=\(idx, privacy: .public) name=\(s.localizedName, privacy: .public) mouse=(\(mouse.x, privacy: .public),\(mouse.y, privacy: .public)) frame=(\(f.minX, privacy: .public),\(f.minY, privacy: .public),\(f.width, privacy: .public),\(f.height, privacy: .public)) visibleFrame=(\(vf.minX, privacy: .public),\(vf.minY, privacy: .public),\(vf.width, privacy: .public),\(vf.height, privacy: .public)) dyFromBottom=\(dyFromBottom, privacy: .public) inHotZone=\(inHotZone, privacy: .public) panelScreen=\(panelScreenIdx, privacy: .public)"
                )
            } else {
                hoverLogger.info(
                    "cursor screen=none mouse=(\(mouse.x, privacy: .public),\(mouse.y, privacy: .public)) dyFromBottom=none inHotZone=false panelScreen=\(panelScreenIdx, privacy: .public)"
                )
            }
        }

    }

    func cancelHoverSwitch() {
        hoverSwitchTimer?.invalidate()
        hoverSwitchTimer = nil
        hoverSwitchTargetScreen = nil
    }

    /// 지연 중에 화면·모드가 바뀌었으면 이동을 취소하고 확정한 화면에서만 깨우기 예약.
    private func commitHoverSwitch() {
        hoverSwitchTimer = nil
        // 마우스가 머문 동안 고정 화면 설정이 바뀌었을 수 있으므로 다시 확인.
        guard hoverScreenSwitchingEnabled else {
            hoverSwitchTargetScreen = nil
            return
        }
        guard let targetScreen = hoverSwitchTargetScreen, let panel = dockPanel else {
            hoverSwitchTargetScreen = nil
            return
        }
        hoverSwitchTargetScreen = nil
        // 마지막 포인터 관찰 뒤 화면을 벗어났을 수 있어 이동 직전에 위치 확인.
        guard targetScreen.frame.contains(NSEvent.mouseLocation) else { return }
        guard let panelScreen = panelCurrentScreen(panel: panel), targetScreen != panelScreen else { return }
        let screens = NSScreen.screens
        let fromIdx = screens.firstIndex(of: panelScreen).map { "\($0)" } ?? "?"
        let toIdx = screens.firstIndex(of: targetScreen).map { "\($0)" } ?? "?"
        let actualWidth = targetScreen.frame.width
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        layoutPanels(on: targetScreen)
        hoverLogger.info(
            "switch toScreen=\(toIdx, privacy: .public) name=\(targetScreen.localizedName, privacy: .public) actualWidth=\(actualWidth, privacy: .public) fromScreen=\(fromIdx, privacy: .public)"
        )
        armEdgeWakeIfNeeded(on: targetScreen, requiresHotZone: false)
    }

    /// 다른 화면의 하단 진입은 포인터 추적 모드에서만 화면 이동을 예약.
    private func handleBottomEdgeProbe(screen: NSScreen?, inHotZone: Bool) {
        guard let screen, let panel = dockPanel else {
            cancelHoverSwitch()
            cancelEdgeWake()
            return
        }

        let panelScreen = panelCurrentScreen(panel: panel)
        if screen != panelScreen {
            // 고정 화면 모드에서는 다른 화면 가장자리에서 화면 전환 타이머를 시작하지 않음.
            guard hoverScreenSwitchingEnabled else {
                cancelEdgeWake()
                cancelHoverSwitch()
                return
            }
            cancelEdgeWake()
            // 한 번 하단에 진입한 뒤에는 같은 화면 안에서 포인터를 올려도 이동 대기 유지.
            if hoverSwitchTargetScreen == screen {
                return
            }
            if inHotZone {
                hoverSwitchTimer?.invalidate()
                hoverSwitchTargetScreen = screen
                let timer = Timer(timeInterval: Self.hoverSwitchDwell, repeats: false) { [weak self] _ in
                    MainActor.assumeIsolated { self?.commitHoverSwitch() }
                }
                RunLoop.main.add(timer, forMode: .common)
                hoverSwitchTimer = timer
            } else {
                cancelHoverSwitch()
            }
            return
        }

        cancelHoverSwitch()
        if inHotZone {
            armEdgeWakeIfNeeded(on: screen)
        } else if edgeWakeTargetScreen == screen, edgeWakeRequiresHotZone {
            cancelEdgeWake()
        }
    }

    /// 메뉴 조작 중에는 가장자리 자동 숨김을 보류.
    func setTaskbarMenuOpen(_ open: Bool) {
        if open { dismissWindowTitleTooltip(suppressCurrentUntilExit: true) }
        setAutoHideInhibitor(.taskbarMenuOpen, active: open)
    }

    /// 억제 집합이 바뀐 경우에만 현재 패널의 숨김 사유와 타이머를 재평가.
    func setAutoHideInhibitor(_ inhibitor: EdgeAutoHideInhibitor, active: Bool) {
        let before = visibilityState
        visibilityState.setInhibitor(inhibitor, active: active)
        if visibilityState != before { reconcilePanelVisibility() }
    }

    /// 전체 화면과 조작 억제를 반영한 뒤 깨우기·유휴 숨김 중 필요한 타이머만 예약.
    func reconcilePanelVisibility() {
        edgeIdleHideTimer?.invalidate()
        edgeIdleHideTimer = nil

        let edgeDelay = settingsStore.edgeAutoHideDelay
        let edgeEnabled = edgeDelay != AppSettingsStore.neverHideDelay
        visibilityState.reconcileEdgeAutoHide(isEnabled: edgeEnabled)

        if edgeDelay == AppSettingsStore.neverHideDelay {
            cancelEdgeWake()
        } else if visibilityState.autoHideInhibitors.isEmpty, !visibilityState.isHiddenForFullscreen {
            if visibilityState.hideReasons.contains(.edgeAutoHide) {
                if EdgeAutoHideRuntimeRules.canArmWake(state: visibilityState, delay: edgeDelay),
                    let screen = screenContainingMouse(),
                    isMouseInBottomHotZone(on: screen)
                {
                    armEdgeWakeIfNeeded(on: screen)
                }
            } else if EdgeAutoHideRuntimeRules.canArmIdleHide(state: visibilityState, delay: edgeDelay),
                isMouseOutsideInteractivePanels()
            {
                armEdgeIdleHideTimer()
            }
        } else {
            cancelEdgeWake()
        }

        applyPanelVisibility()
    }

    /// 포인터가 바나 메뉴로 돌아오면 유휴 숨김 대기를 취소.
    private func updateEdgeIdleTimerFromMouse() {
        guard EdgeAutoHideRuntimeRules.canArmIdleHide(state: visibilityState, delay: settingsStore.edgeAutoHideDelay)
        else { return }

        if isMouseOutsideInteractivePanels() {
            if edgeIdleHideTimer == nil {
                armEdgeIdleHideTimer()
            }
        } else {
            edgeIdleHideTimer?.invalidate()
            edgeIdleHideTimer = nil
        }
    }

    private func armEdgeIdleHideTimer() {
        guard let interval = EdgeAutoHideRuntimeRules.idleHideInterval(for: settingsStore.edgeAutoHideDelay) else {
            return
        }
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.edgeIdleHideTimerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeIdleHideTimer = timer
    }

    /// 대기 중 조건이 달라졌을 수 있어 타이머 만료 시 포인터 위치와 억제 상태를 재확인.
    private func edgeIdleHideTimerFired() {
        edgeIdleHideTimer = nil
        guard EdgeAutoHideRuntimeRules.canArmIdleHide(state: visibilityState, delay: settingsStore.edgeAutoHideDelay),
            isMouseOutsideInteractivePanels()
        else { return }
        visibilityState.setEdgeAutoHidden(true)
        reconcilePanelVisibility()
    }

    /// 현재 패널의 화면에만 깨우기 예약. 화면 이동에서 시작한 대기는 일반 하단 대기보다 우선.
    private func armEdgeWakeIfNeeded(on screen: NSScreen, requiresHotZone: Bool = true) {
        // 固定到某屏：唤醒探测只认**面板实际所在的屏**（不是存的固定屏——固定屏被拔、
        // 条落在回退屏时，回退屏照常唤醒）。这里是所有武装路径的单一咽喉，
        // 包括 reconcilePanelVisibility 里按 screenContainingMouse() 的那条。
        if !hoverScreenSwitchingEnabled,
            let panel = dockPanel, panelCurrentScreen(panel: panel) != screen
        {
            return
        }
        guard EdgeAutoHideRuntimeRules.canArmWake(state: visibilityState, delay: settingsStore.edgeAutoHideDelay) else {
            return
        }
        if edgeWakeTargetScreen == screen,
            edgeWakeTimer != nil,
            edgeWakeRequiresHotZone == requiresHotZone
        {
            return
        }
        cancelEdgeWake()
        edgeWakeTargetScreen = screen
        edgeWakeRequiresHotZone = requiresHotZone
        let timer = Timer(timeInterval: settingsStore.edgeAutoHideDelay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.edgeWakeTimerFired() }
        }
        RunLoop.main.add(timer, forMode: .common)
        edgeWakeTimer = timer
    }

    /// 예약한 화면·위치·설정이 모두 유효할 때만 가장자리 숨김을 해제.
    private func edgeWakeTimerFired() {
        edgeWakeTimer = nil
        guard let screen = edgeWakeTargetScreen, currentScreen == screen,
            edgeWakeShouldStillFire(on: screen),
            EdgeAutoHideRuntimeRules.canArmWake(state: visibilityState, delay: settingsStore.edgeAutoHideDelay)
        else {
            edgeWakeTargetScreen = nil
            edgeWakeRequiresHotZone = true
            return
        }
        edgeWakeTargetScreen = nil
        edgeWakeRequiresHotZone = true
        visibilityState.setEdgeAutoHidden(false)
        reconcilePanelVisibility()
    }

    func cancelEdgeWake() {
        edgeWakeTimer?.invalidate()
        edgeWakeTimer = nil
        edgeWakeTargetScreen = nil
        edgeWakeRequiresHotZone = true
    }

    private func edgeWakeShouldStillFire(on screen: NSScreen) -> Bool {
        if edgeWakeRequiresHotZone {
            return isMouseInBottomHotZone(on: screen)
        }
        return screen.frame.contains(NSEvent.mouseLocation)
    }

    /// 논리적 표시 상태가 달라질 때만 패널과 부속 창의 실제 표시 상태를 변경.
    func applyPanelVisibility() {
        guard !isSuspendedForPermissionLoss else { return }
        let shouldShow = visibilityState.isVisible
        guard shouldShow != panelsAreVisible else { return }
        if Self.edgeHoverTraceEnabled { logEdgeHoverTrace(shouldShow: shouldShow) }
        if shouldShow {
            setPanelsLogicallyVisible(true)
            // 전체 화면 종료로 나타나는 패널에만 페이드인 적용. 가장자리 입력은 즉시 반영.
            let fadeIn = lastHideWasForFullscreen
            lastHideWasForFullscreen = false
            let fadingPanels = allSpacesPanels
            if fadeIn { for panel in fadingPanels { panel.alphaValue = 0 } }
            dockPanel?.orderFrontRegardless()
            // 표시 전환으로 데스크톱 소속을 잃은 경우에만 복구.
            pinResidentPanelsIfNeeded()
            if fadeIn {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.32
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    for panel in fadingPanels { panel.animator().alphaValue = 1 }
                }
            }
            // 패널을 숨기는 동안 전체 화면 Space가 사라졌을 수 있으므로 데스크톱 소속을 확인.
            repairAllSpacesMembershipIfNeeded()
        } else {
            orderOutTaskbarPanels()
        }
    }

    func closeTaskbarAccessories() {
        closeStartMenu()
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
    }

    func orderOutTaskbarPanels() {
        // 시작 메뉴를 닫으면 숨김 억제가 풀려 표시 상태 재평가 가능.
        setPanelsLogicallyVisible(false)
        closeTaskbarAccessories()
        dockPanel?.orderOut(nil)
        dockPanel?.alphaValue = 1
    }

    /// Space 페이드 시작과 패널 숨김 사이의 중복 상태 알림 방지.
    func setPanelsLogicallyVisible(_ visible: Bool) {
        if !visible { lastHideWasForFullscreen = visibilityState.isHiddenForFullscreen }
        guard panelsAreVisible != visible else { return }
        DiagnosticVisibilityRecorder.shared.noteVisibilityChange(
            unit: stripSurfaceID,
            screen: currentScreen.flatMap { DisplayIdentity.uuidString(for: $0) } ?? fixedUnitDisplayUUID ?? "?",
            previousVisible: panelsAreVisible,
            visible: visible,
            reasons: visibilityState.hideReasons,
            source: diagnosticFullscreenSource
        )
        panelsAreVisible = visible
        onLogicalVisibilityChanged?(visible)
    }

    /// 실제 표시 전환 시 단조 시각, 포인터 위치, 가장자리 감지 결과와 지연 설정을 함께 기록.
    private func logEdgeHoverTrace(shouldShow: Bool) {
        let mouse = NSEvent.mouseLocation
        let inHotZone = currentScreen.map(isMouseInBottomHotZone(on:)) ?? false
        let inPanelRect = dockPanel?.frame.contains(mouse) ?? false
        print(
            String(
                format: "[edgehover] %@ t=%.4f mouse=(%.1f,%.1f) hotZone=%@ panelRect=%@ delay=%.2f reasons=%@",
                shouldShow ? "SHOW" : "HIDE",
                CACurrentMediaTime(),
                mouse.x,
                mouse.y,
                inHotZone ? "1" : "0",
                inPanelRect ? "1" : "0",
                settingsStore.edgeAutoHideDelay,
                "\(visibilityState.hideReasons)"
            )
        )
    }

    private func screenContainingMouse() -> NSScreen? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(mouse) }
    }

    private func isMouseInBottomHotZone(on screen: NSScreen) -> Bool {
        let mouse = NSEvent.mouseLocation
        guard screen.frame.contains(mouse) else { return false }
        return mouse.y - screen.frame.minY <= Self.hoverHotZone
    }

    /// 바와 열린 시작 메뉴를 상호작용 영역으로 계산하고 유한 깨우기 지연에서는 하단 가장자리도 포함.
    func isMouseOutsideInteractivePanels() -> Bool {
        let mouse = NSEvent.mouseLocation
        if let dock = dockPanel, dock.frame.contains(mouse) { return false }
        if startMenu.isOpen, startMenu.panel?.frame.contains(mouse) == true { return false }
        // 유한한 깨우기 지연을 사용할 때는 하단 가장자리에서 대기 중인 숨김과 깨우기가 충돌하지 않게 처리.
        if EdgeAutoHideRuntimeRules.bottomHotZoneSuppressesIdleHide(delay: settingsStore.edgeAutoHideDelay),
            let screen = currentScreen, isMouseInBottomHotZone(on: screen)
        {
            return false
        }
        return true
    }
}
