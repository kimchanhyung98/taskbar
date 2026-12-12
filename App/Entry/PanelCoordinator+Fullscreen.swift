import AppKit
import ApplicationServices
import Combine
import QuartzCore
import SwiftUI
import os

struct FullscreenIntentTransaction {
    let generation: UInt64
    let pid: pid_t
    let focusedWindowID: CGWindowID
    let screenCGFrame: CGRect
}
struct FullscreenSpaceHold {
    let generation: UInt64
    let pid: pid_t?
    let screenCGFrame: CGRect?
}

extension PanelCoordinator {
    // MARK: - 전체 화면 감시

    /// Space 전환·활성 앱 알림을 받고 전체 화면으로 숨은 패널은 5초마다 다시 확인.
    func setupFullscreenMonitor() {
        let nc = NSWorkspace.shared.notificationCenter
        // 전체 화면 전환 예측은 알림 순서에 민감하므로 메인 스레드에서 전달된 알림을 동기 처리.
        workspaceObserverTokens.append(
            nc.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification,
                object: nil,
                queue: nil
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.handleSpaceChange() }
            }
        )
        workspaceObserverTokens.append(
            nc.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: nil
            ) { [weak self] note in
                MainActor.assumeIsolated { self?.handleAppActivated(note) }
            }
        )
        lastActiveApplicationPID =
            NSWorkspace.shared.runningApplications.first(where: { $0.isActive })?.processIdentifier
        fullscreenReconcileTimer = Timer.scheduledTimer(withTimeInterval: 5.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.fullscreenReconcileIfNeeded() }
        }
        fullscreenReconcileTimer?.tolerance = 0.5
    }

    /// 화면이 바뀌면 이전 조회·예측을 취소하고 새 화면의 전체 화면 여부를 확인.
    func refreshFullscreenForPanelDisplay() {
        let screen = currentScreen
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        guard fullscreenDisplay.move(to: number?.uint32Value, frame: screen.map(Self.toCGRect)) else { return }
        fullscreenProbeGeneration &+= 1
        endOverlayWindowWatch()
        if let hold = fullscreenSpaceHold { finishFullscreenSpaceHold(generation: hold.generation) }
        if let generation = fullscreenSpaceIntentGeneration {
            cancelFullscreenSpaceArrowIntent(generation: generation, reason: "panel-screen-changed")
        }
        if let transaction = fullscreenIntentTransaction {
            cancelFullscreenIntent(generation: transaction.generation, reason: "panel-screen-changed")
        }
        guard screen != nil else { return }
        let fullscreen =
            checkFullscreenViaCGSync() || (Self.slsVerdictEnabled && fullscreenVerdictFromSpaceLayout() == true)
        applyFullscreenVisibility(fullscreen, source: "panel-screen")
        triggerAsyncFullscreenCheck(source: "panel-screen-ax")
    }

    /// 예측 경로를 비활성화할 때 확인 대기 중인 요청도 취소.
    func setFullscreenIntentRouting(enabled: Bool) {
        fullscreenIntentRoutingEnabled = enabled && !isSuspendedForPermissionLoss
        guard !fullscreenIntentRoutingEnabled else { return }
        if let transaction = fullscreenIntentTransaction {
            cancelFullscreenIntent(generation: transaction.generation, reason: "disabled")
        }
        if let spaceGeneration = fullscreenSpaceIntentGeneration {
            cancelFullscreenSpaceArrowIntent(generation: spaceGeneration, reason: "disabled")
        }
    }

    /// Space 전환 직후 CG로 먼저 확인하고 전환이 아직 안정되지 않았으면 AX로 재확인.
    private func handleSpaceChange() {
        dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        let spaceHoldGeneration = beginFullscreenSpaceHold(
            pid: lastActiveApplicationPID,
            confirmationDelay: FullscreenSpaceHoldDecision.postSpaceConfirmationDelay
        )
        // 패널이 다시 보이기 전에 메인 스레드에서 CG만 사용해 먼저 판정.
        let cgFullscreen = checkFullscreenViaCGSync()
        applyFullscreenVisibility(
            cgFullscreen,
            source: "space-cg",
            expectedIntentGeneration: fullscreenIntentTransaction?.generation,
            pid: lastActiveApplicationPID,
            screenCGFrame: currentPanelScreenCGFrame(),
            expectedSpaceHoldGeneration: spaceHoldGeneration
        )
        // 0이 아닌 레이어의 게임처럼 CG가 놓치는 창은 비동기 AX 조회로 보완.
        if !cgFullscreen || fullscreenIntentTransaction == nil {
            triggerAsyncFullscreenCheck(
                expectedSpaceHoldGeneration: spaceHoldGeneration,
                source: "space-ax"
            )
        }
        // Space 전환 시 패널이 각 데스크톱에 계속 속하는지 확인.
        repairAllSpacesMembershipIfNeeded()
    }

    /// 활성 앱이 바뀌면 이전 앱의 전체 화면 예측을 취소하고 새 PID의 포커스 창을 확인.
    private func handleAppActivated(_ note: Notification) {
        // 알림 시점에 실제로 활성화된 앱을 사용.
        let activated = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        lastActiveApplicationPID = activated?.processIdentifier
        let spaceHoldGeneration = beginFullscreenSpaceHold(
            pid: lastActiveApplicationPID,
            confirmationDelay: FullscreenSpaceHoldDecision.activationFallbackDelay
        )
        cancelFullscreenIntentIfContextChanged(activePID: activated?.processIdentifier)
        triggerAsyncFullscreenCheck(
            pid: lastActiveApplicationPID,
            expectedSpaceHoldGeneration: spaceHoldGeneration,
            source: "app-activation-ax"
        )
    }

    // MARK: - 메인 스레드에서 CG로 전체 화면 판정

    /// 패널 화면의 가장 앞쪽 큰 창이 화면 전체를 덮는지 CG 좌표에서 동기 확인.
    private func checkFullscreenViaCGSync() -> Bool {
        guard let screenCGFrame = currentPanelScreenCGFrame() else { return false }
        let ourPID = pid_t(ProcessInfo.processInfo.processIdentifier)
        guard
            let candidate = WindowLiftCGWindowProbe.frontmostLargeWindow(
                on: screenCGFrame,
                excludingPID: ourPID
            )
        else { return false }

        let cgBounds = candidate.quartzFrame
        let t: CGFloat = 8
        return abs(cgBounds.width - screenCGFrame.width) < t
            && abs(cgBounds.height - screenCGFrame.height) < t
            && abs(cgBounds.minX - screenCGFrame.minX) < t
            && abs(cgBounds.minY - screenCGFrame.minY) < t
    }

    // MARK: - AX 비동기 조회로 전체 화면 판정 보완

    /// AX 조회는 별도 작업에서 실행하고 화면 이동·새 조회·권한 해제 전의 결과는 폐기.
    private func triggerAsyncFullscreenCheck(
        pid explicitPID: pid_t? = nil,
        expectedSpaceHoldGeneration explicitSpaceHoldGeneration: UInt64? = nil,
        isFinalSpaceIntentVerdict: Bool = false,
        source: String = "ax"
    ) {
        guard let screenCGFrame = currentPanelScreenCGFrame() else { return }
        let frontPID = explicitPID ?? lastActiveApplicationPID
        fullscreenProbeGeneration &+= 1
        let probeGeneration = fullscreenProbeGeneration
        let expectedIntentGeneration = fullscreenIntentTransaction?.generation
        let expectedSpaceHoldGeneration = explicitSpaceHoldGeneration ?? fullscreenSpaceHold?.generation
        // 보류 타이머가 끝나면 주기 조회가 앞선 최종 조회를 대체해도 같은 세대의 판정을 마무리.
        let isFinalSpaceHoldWindowedConfirmation = expectedSpaceHoldGeneration != nil && fullscreenSpaceHoldTimer == nil
        Task.detached { [weak self] in
            let probe = Self.detectFullscreenViaAX(pid: frontPID, screenCGFrame: screenCGFrame)
            await MainActor.run { [weak self] in
                guard let self else { return }
                // AX 조회를 기다리는 동안 다른 화면으로 옮겼거나 권한이 사라진 패널은 갱신하지 않음.
                guard probeGeneration == self.fullscreenProbeGeneration,
                    !self.isSuspendedForPermissionLoss, self.currentPanelScreenCGFrame() == screenCGFrame
                else {
                    return
                }
                let verdict = probe.verdict
                // 포커스가 다른 화면에 있으면 현재 화면의 Space를 조회. 결과가 없으면 중간 판정을 보류하고 최종 판정에는 이 화면의 CG 값을 사용.
                let fullscreen: Bool
                let resolvedSource: String
                switch verdict {
                case .fullscreen:
                    fullscreen = true
                    resolvedSource = source
                case .windowed:
                    fullscreen = false
                    resolvedSource = source
                case .notOnThisScreen:
                    guard Self.slsVerdictEnabled else {
                        fullscreen = false
                        resolvedSource = source
                        break
                    }
                    if let fromSpace = self.fullscreenVerdictFromSpaceLayout() {
                        fullscreen = fromSpace
                        resolvedSource = "\(source)-sls"
                    } else if isFinalSpaceHoldWindowedConfirmation || isFinalSpaceIntentVerdict {
                        fullscreen = self.checkFullscreenViaCGSync()
                        resolvedSource = "\(source)-cgfallback"
                    } else {
                        return
                    }
                }
                self.applyFullscreenVisibility(
                    fullscreen,
                    source: resolvedSource,
                    expectedIntentGeneration: expectedIntentGeneration,
                    pid: frontPID,
                    screenCGFrame: screenCGFrame,
                    expectedSpaceHoldGeneration: expectedSpaceHoldGeneration,
                    isFinalSpaceHoldWindowedConfirmation: isFinalSpaceHoldWindowedConfirmation,
                    isFinalSpaceIntentVerdict: isFinalSpaceIntentVerdict
                )
                self.reconcileOverlayWindowWatch(overlayWindowID: probe.overlayWindowID)
            }
        }
    }

    // MARK: - 종료 이벤트가 없는 전체 화면 창 감시

    /// 화면 크기로 전체 화면을 판정한 경우에만 해당 창의 소멸·이동 감시.
    /// 타이머는 AX 재확인만 요청하고 숨김 자체는 AX 판정 결과로 결정.
    private func reconcileOverlayWindowWatch(overlayWindowID: CGWindowID?) {
        guard let overlayWindowID, visibilityState.hideReasons.contains(.fullscreen) else {
            endOverlayWindowWatch()
            return
        }
        beginOverlayWindowWatch(windowID: overlayWindowID)
    }

    /// 같은 오버레이의 중복 타이머를 피하고 감시 대상이 바뀌면 이전 타이머부터 해제.
    private func beginOverlayWindowWatch(windowID: CGWindowID) {
        guard Self.overlayWindowWatchEnabled else { return }
        if overlayWindowWatchID == windowID, overlayWindowWatchTimer != nil { return }
        endOverlayWindowWatch()
        overlayWindowWatchID = windowID
        let timer = Timer(timeInterval: OverlayWindowWatch.tickInterval, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.overlayWindowWatchTick() }
        }
        timer.tolerance = 0.05
        RunLoop.main.add(timer, forMode: .common)
        overlayWindowWatchTimer = timer
    }

    func endOverlayWindowWatch() {
        overlayWindowWatchTimer?.invalidate()
        overlayWindowWatchTimer = nil
        overlayWindowWatchID = nil
    }

    /// 감시하던 창이 사라지거나 화면 크기에서 벗어나면 전체 화면 여부를 다시 확인.
    private func overlayWindowWatchTick() {
        guard let windowID = overlayWindowWatchID,
            visibilityState.hideReasons.contains(.fullscreen),
            let screenCGFrame = currentPanelScreenCGFrame()
        else {
            endOverlayWindowWatch()
            return
        }
        let observation = Self.cgWindowObservation(of: windowID)
        guard
            OverlayWindowWatch.shouldRecheck(
                isOnscreen: observation?.isOnscreen,
                bounds: observation?.bounds,
                screenCGFrame: screenCGFrame
            )
        else { return }
        endOverlayWindowWatch()
        triggerAsyncFullscreenCheck(source: "overlay-gone-ax")
    }

    /// WindowServer에서 창을 찾지 못하면 nil 반환.
    nonisolated private static func cgWindowObservation(of windowID: CGWindowID) -> (isOnscreen: Bool, bounds: CGRect?)?
    {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
            let info = list.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID })
        else { return nil }
        let isOnscreen = (info[kCGWindowIsOnscreen as String] as? Bool) ?? false
        let bounds = (info[kCGWindowBounds as String] as? NSDictionary).flatMap {
            CGRect(dictionaryRepresentation: $0 as CFDictionary)
        }
        return (isOnscreen, bounds)
    }

    /// 전체 화면 때문에 숨은 패널만 주기적으로 재확인.
    private func fullscreenReconcileIfNeeded() {
        guard visibilityState.hideReasons.contains(.fullscreen) else { return }
        triggerAsyncFullscreenCheck()
    }

    /// 입력 예측과 Space 전환 보류를 먼저 해소한 뒤 해당 화면의 최종 숨김 상태를 반영.
    private func applyFullscreenVisibility(
        _ isFullscreen: Bool,
        source: String,
        expectedIntentGeneration: UInt64? = nil,
        pid: pid_t? = nil,
        screenCGFrame: CGRect? = nil,
        expectedSpaceHoldGeneration: UInt64? = nil,
        isFinalSpaceHoldWindowedConfirmation: Bool = false,
        isFinalSpaceIntentVerdict: Bool = false
    ) {
        // 진행 중인 방향키 예측은 자체 확인 절차에서 마무리.
        if let spaceGeneration = fullscreenSpaceIntentGeneration {
            if isFullscreen {
                guard visibilityState.confirmFullscreenTransition(generation: spaceGeneration) else {
                    return
                }
                clearFullscreenSpaceArrowIntent()
                fullscreenIntentLogger.notice(
                    "space-confirmed source=\(source, privacy: .public) generation=\(spaceGeneration, privacy: .public)"
                )
                closeStartMenu()
                dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
                diagnosticFullscreenSource = source
                diagnosticFullscreenVerdict = true
                reconcilePanelVisibility()
                logFullscreenVerdict(true, source: source)
                return
            }
            // Space 전환 직후에는 CG가 이전 화면 상태를 보고할 수 있으므로 안정화 후 확인.
            guard isFinalSpaceIntentVerdict else {
                if source == "space-cg" {
                    scheduleFullscreenSpaceIntentVerdict(generation: spaceGeneration)
                }
                return
            }
            cancelFullscreenSpaceArrowIntent(generation: spaceGeneration, reason: "space-windowed")
        }
        switch FullscreenSpaceHoldDecision.disposition(
            isFullscreenVerdict: isFullscreen,
            expectedGeneration: expectedSpaceHoldGeneration,
            activeGeneration: fullscreenSpaceHold?.generation,
            isFinalWindowedConfirmation: isFinalSpaceHoldWindowedConfirmation
        ) {
        case .stale:
            return
        case .hold:
            return
        case .apply:
            if let hold = fullscreenSpaceHold {
                finishFullscreenSpaceHold(generation: hold.generation)
            }
        }
        if isFullscreen {
            if let transaction = fullscreenIntentTransaction {
                guard expectedIntentGeneration == transaction.generation,
                    pid == transaction.pid,
                    screenCGFrame == transaction.screenCGFrame,
                    isFullscreenIntentContextCurrent(transaction),
                    visibilityState.confirmFullscreenTransition(generation: transaction.generation)
                else {
                    return
                }
                finishFullscreenIntentTransaction()
                fullscreenIntentLogger.notice(
                    "confirmed source=\(source, privacy: .public) generation=\(transaction.generation, privacy: .public)"
                )
            } else {
                visibilityState.setFullscreen(true)
            }
            closeStartMenu()
            dismissWindowTitleTooltip(suppressCurrentUntilExit: true)
        } else {
            if fullscreenIntentTransaction != nil { return }
            visibilityState.setFullscreen(false)
        }
        diagnosticFullscreenSource = source
        diagnosticFullscreenVerdict = isFullscreen
        reconcilePanelVisibility()
        logFullscreenVerdict(isFullscreen, source: source)
    }

    /// 작업표시줄의 표시 상태가 달라진 원인을 추적할 수 있게 판정 경로와 숨김 이유를 함께 기록.
    private func logFullscreenVerdict(_ isFullscreen: Bool, source: String) {
        let reasons = visibilityState.hideReasons
        var parts: [String] = []
        if reasons.contains(.fullscreen) { parts.append("fullscreen") }
        if reasons.contains(.fullscreenTransitionPending) { parts.append("pending") }
        if reasons.contains(.edgeAutoHide) { parts.append("edge") }
        let reasonText = parts.isEmpty ? "none" : parts.joined(separator: "+")
        logger.info(
            "[fullscreen] active=\(isFullscreen, privacy: .public) source=\(source, privacy: .public) reasons=\(reasonText, privacy: .public) pid=\(self.lastActiveApplicationPID ?? -1, privacy: .public)"
        )
    }

    /// 입력 요청은 모든 화면이 받되 실제 대상 화면의 작업표시줄만 처리.
    func beginFullscreenIntent(_ request: FullscreenIntentRequest) {
        guard fullscreenIntentRoutingEnabled,
            fullscreenIntentTransaction == nil,
            request.screenCGFrame == currentPanelScreenCGFrame(),
            lastActiveApplicationPID == request.pid
        else {
            return
        }
        // 즉시 숨김이 Space 페이드를 대체하면 이전 타이머도 해제.
        if fullscreenSpaceIntentGeneration != nil { clearFullscreenSpaceArrowIntent() }
        fullscreenIntentGeneration &+= 1
        let generation = fullscreenIntentGeneration
        fullscreenProbeGeneration &+= 1
        fullscreenIntentTransaction = FullscreenIntentTransaction(
            generation: generation,
            pid: request.pid,
            focusedWindowID: request.focusedWindowID,
            screenCGFrame: request.screenCGFrame
        )
        fullscreenIntentTimeoutTimer?.invalidate()
        visibilityState.beginFullscreenTransition(generation: generation)

        diagnosticFullscreenSource = request.source.rawValue + "-prediction"

        orderOutPanelsForFullscreenPrediction()
        fullscreenIntentLogger.notice(
            "pending source=\(request.source.rawValue, privacy: .public) generation=\(generation, privacy: .public) pid=\(request.pid, privacy: .public)"
        )

        let timer = Timer(timeInterval: 1.2, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelFullscreenIntent(generation: generation, reason: "timeout")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fullscreenIntentTimeoutTimer = timer

        DispatchQueue.main.async { [weak self] in
            guard let self, self.fullscreenIntentTransaction?.generation == generation else { return }
            self.reconcilePanelVisibility()
        }
    }

    /// 만료되거나 취소된 예측과 같은 세대의 대기만 해제하고 진행 중이던 AX 조회 무효화.
    func cancelFullscreenIntent(generation: UInt64, reason: String) {
        guard fullscreenIntentTransaction?.generation == generation,
            visibilityState.timeoutFullscreenTransition(generation: generation)
        else {
            return
        }
        finishFullscreenIntentTransaction()
        fullscreenProbeGeneration &+= 1
        diagnosticFullscreenSource = "intent-cancel-" + reason
        fullscreenIntentLogger.notice(
            "cancelled reason=\(reason, privacy: .public) generation=\(generation, privacy: .public)"
        )
        reconcilePanelVisibility()
    }

    private func finishFullscreenIntentTransaction() {
        fullscreenIntentTransaction = nil
        fullscreenIntentTimeoutTimer?.invalidate()
        fullscreenIntentTimeoutTimer = nil
    }

    /// 입력이 보류된 동안에는 애니메이션을 기다리지 않고 보조 패널도 즉시 숨김.
    private func orderOutPanelsForFullscreenPrediction() {
        edgeIdleHideTimer?.invalidate()
        edgeIdleHideTimer = nil
        cancelEdgeWake()

        dragController.cancelDrag()
        orderOutTaskbarPanels()
    }

    // MARK: - 전체 화면 Space 전환 예측

    /// Space 전환 알림은 WindowServer의 전환 화면 캡처보다 늦게 도착하므로, 인접한 전체 화면으로 이동하는 입력을 전달하기 전에 패널을 숨김.
    func beginFullscreenSpaceIntent(direction: SpaceSwitchDirection) {
        guard fullscreenIntentRoutingEnabled,
            fullscreenIntentTransaction == nil,
            fullscreenSpaceIntentGeneration == nil,
            !isSuspendedForPermissionLoss,
            !visibilityState.hideReasons.contains(.fullscreen)
        else {
            return
        }
        fullscreenIntentGeneration &+= 1
        let generation = fullscreenIntentGeneration
        fullscreenSpaceIntentGeneration = generation
        fullscreenProbeGeneration &+= 1
        visibilityState.beginFullscreenTransition(generation: generation)

        diagnosticFullscreenSource = "space-intent-" + direction.rawValue

        // 키보드나 제스처로 Space를 전환할 때만 페이드아웃할 여유가 있음. 전체 화면 버튼 경로는 즉시 숨김.
        // 비동기 재검사가 진행 중인 페이드아웃을 중단하지 않도록 논리 상태부터 반영.
        setPanelsLogicallyVisible(false)
        let fadingPanels = allSpacesPanels
        NSAnimationContext.runAnimationGroup(
            { ctx in
                ctx.duration = 0.15
                for panel in fadingPanels { panel.animator().alphaValue = 0 }
            },
            completionHandler: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isSuspendedForPermissionLoss,
                        self.fullscreenIntentGeneration == generation
                    else { return }
                    // 페이드 중 전체 화면 전환이 확정되면 대기 세대가 해제돼도 패널 숨김.
                    if self.visibilityState.isHiddenForFullscreen {
                        self.orderOutPanelsForFullscreenPrediction()
                    } else if self.visibilityState.isVisible {
                        for panel in fadingPanels { panel.alphaValue = 1 }
                    } else {
                        self.orderOutTaskbarPanels()
                    }
                }
            }
        )
        fullscreenIntentLogger.notice(
            "space-pending generation=\(generation, privacy: .public) direction=\(direction.rawValue, privacy: .public)"
        )

        // 입력부터 전체 화면 확인까지 1초 이상 걸리는 경우가 있어 2초 동안 기다림.
        let timer = Timer(timeInterval: 2.0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.cancelFullscreenSpaceArrowIntent(generation: generation, reason: "timeout")
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fullscreenSpaceIntentTimer = timer

        DispatchQueue.main.async { [weak self] in
            guard let self, self.fullscreenSpaceIntentGeneration == generation else { return }
            self.reconcilePanelVisibility()
        }
    }

    /// 방향키로 시작한 Space 예측이 확인되지 않으면 해당 세대의 숨김만 취소.
    private func cancelFullscreenSpaceArrowIntent(generation: UInt64, reason: String) {
        guard fullscreenSpaceIntentGeneration == generation,
            visibilityState.timeoutFullscreenTransition(generation: generation)
        else {
            return
        }
        clearFullscreenSpaceArrowIntent()
        fullscreenProbeGeneration &+= 1
        diagnosticFullscreenSource = "space-intent-cancel-" + reason
        fullscreenIntentLogger.notice(
            "space-cancelled reason=\(reason, privacy: .public) generation=\(generation, privacy: .public)"
        )
        reconcilePanelVisibility()
    }

    /// Space 전환 확인·시간 초과 타이머를 함께 정리.
    func clearFullscreenSpaceArrowIntent() {
        fullscreenSpaceIntentGeneration = nil
        fullscreenSpaceIntentTimer?.invalidate()
        fullscreenSpaceIntentTimer = nil
        fullscreenSpaceIntentVerdictTimer?.invalidate()
        fullscreenSpaceIntentVerdictTimer = nil
    }

    /// Space 전환 직후의 CG 상태는 지연될 수 있으므로 안정화 후 최종 판정으로 예측을 해제.
    private func scheduleFullscreenSpaceIntentVerdict(generation: UInt64) {
        guard fullscreenSpaceIntentVerdictTimer == nil else { return }
        let timer = Timer(
            timeInterval: FullscreenSpaceHoldDecision.postSpaceConfirmationDelay,
            repeats: false
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resolveFullscreenSpaceArrowIntent(generation: generation)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fullscreenSpaceIntentVerdictTimer = timer
    }

    /// Space 이동이 안정된 뒤 동기 CG 확인을 적용하고 필요한 경우 AX로 최종 판정.
    private func resolveFullscreenSpaceArrowIntent(generation: UInt64) {
        guard fullscreenSpaceIntentGeneration == generation else { return }
        fullscreenSpaceIntentVerdictTimer = nil
        if checkFullscreenViaCGSync() {
            applyFullscreenVisibility(true, source: "space-intent-delayed-cg")
            return
        }
        triggerAsyncFullscreenCheck(
            isFinalSpaceIntentVerdict: true,
            source: "space-intent-final-ax"
        )
    }

    /// 이미 전체 화면인 패널에서는 앱과 화면이 같은 전환 알림을 하나의 보류 세대로 묶음.
    @discardableResult
    private func beginFullscreenSpaceHold(
        pid: pid_t?,
        confirmationDelay: TimeInterval
    ) -> UInt64? {
        guard
            FullscreenSpaceHoldDecision.shouldBegin(
                isFullscreen: visibilityState.hideReasons.contains(.fullscreen),
                hasInputIntent: fullscreenIntentTransaction != nil || fullscreenSpaceIntentGeneration != nil
            )
        else {
            return nil
        }

        let screenCGFrame = currentPanelScreenCGFrame()
        let hold: FullscreenSpaceHold
        if let current = fullscreenSpaceHold,
            current.pid == pid,
            current.screenCGFrame == screenCGFrame
        {
            hold = current
        } else {
            fullscreenSpaceHoldGeneration &+= 1
            fullscreenProbeGeneration &+= 1
            hold = FullscreenSpaceHold(
                generation: fullscreenSpaceHoldGeneration,
                pid: pid,
                screenCGFrame: screenCGFrame
            )
            fullscreenSpaceHold = hold
        }
        scheduleFullscreenSpaceHoldConfirmation(
            generation: hold.generation,
            after: confirmationDelay
        )
        return hold.generation
    }

    /// 연속된 전환 알림은 기존 대기를 교체하고 마지막 알림을 기준으로 확인.
    private func scheduleFullscreenSpaceHoldConfirmation(
        generation: UInt64,
        after delay: TimeInterval
    ) {
        fullscreenSpaceHoldTimer?.invalidate()
        let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.confirmFullscreenSpaceHoldWindowed(generation: generation)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fullscreenSpaceHoldTimer = timer
    }

    /// 보류 중 앱이나 화면이 달라지면 현재 대상으로 재조회하고 일치하면 최종 AX 확인 요청.
    private func confirmFullscreenSpaceHoldWindowed(generation: UInt64) {
        guard let hold = fullscreenSpaceHold,
            hold.generation == generation
        else {
            return
        }
        guard hold.pid == lastActiveApplicationPID,
            hold.screenCGFrame == currentPanelScreenCGFrame()
        else {
            finishFullscreenSpaceHold(generation: generation)
            triggerAsyncFullscreenCheck(pid: lastActiveApplicationPID)
            return
        }
        fullscreenSpaceHoldTimer = nil
        // 전체 화면 종료 시 CG의 이전 상태가 남을 수 있으므로 AX로 최종 확인. CG 결과는 진단용으로 보관.
        let cgFullscreen = checkFullscreenViaCGSync()
        triggerAsyncFullscreenCheck(
            pid: hold.pid,
            expectedSpaceHoldGeneration: generation,
            source: cgFullscreen ? "space-hold-final-ax-cgtrue" : "space-hold-final-ax"
        )
    }

    private func finishFullscreenSpaceHold(generation: UInt64) {
        guard fullscreenSpaceHold?.generation == generation else { return }
        fullscreenSpaceHoldTimer?.invalidate()
        fullscreenSpaceHoldTimer = nil
        fullscreenSpaceHold = nil
    }

    /// 활성 앱이나 패널 화면이 요청 시점과 달라진 예측을 취소.
    func cancelFullscreenIntentIfContextChanged(activePID: pid_t? = nil) {
        guard let transaction = fullscreenIntentTransaction else { return }
        let currentPID = activePID ?? lastActiveApplicationPID
        guard currentPID != transaction.pid || currentPanelScreenCGFrame() != transaction.screenCGFrame else {
            return
        }
        cancelFullscreenIntent(generation: transaction.generation, reason: "context-changed")
    }

    private func isFullscreenIntentContextCurrent(_ transaction: FullscreenIntentTransaction) -> Bool {
        NSRunningApplication(processIdentifier: transaction.pid)?.isActive == true
            && currentPanelScreenCGFrame() == transaction.screenCGFrame
    }

    /// 활성 앱·포커스·창 소멸 알림이 요청의 대상과 충돌하면 대기 중인 예측을 종료.
    func handleFullscreenIntentContextChange(
        _ change: FullscreenIntentMonitor.ContextChange
    ) {
        if case let .activeApplication(pid) = change {
            lastActiveApplicationPID = pid
        }
        guard let transaction = fullscreenIntentTransaction else { return }
        switch change {
        case let .activeApplication(pid):
            if pid != transaction.pid {
                cancelFullscreenIntent(generation: transaction.generation, reason: "app-changed")
            }
        case .focusedWindow:
            cancelFullscreenIntent(generation: transaction.generation, reason: "focus-changed")
        case let .windowDestroyed(windowID):
            if windowID == nil || windowID == transaction.focusedWindowID {
                cancelFullscreenIntent(generation: transaction.generation, reason: "window-destroyed")
            }
        }
    }

    func currentPanelScreenCGFrame() -> CGRect? {
        currentScreen.map(Self.toCGRect)
    }

    struct FullscreenAXProbe {
        let verdict: FullscreenAXVerdict
        /// AXFullScreen 표시 없이 창 크기로 전체 화면을 판정했을 때만 감시할 창 ID.
        let overlayWindowID: CGWindowID?
    }

    /// 포커스된 앱이나 창을 읽을 수 없을 때는 일반 창 상태로 취급.
    nonisolated private static func detectFullscreenViaAX(pid: pid_t?, screenCGFrame: CGRect) -> FullscreenAXProbe {
        guard let pid else { return FullscreenAXProbe(verdict: .windowed, overlayWindowID: nil) }
        let reader = AXWindowReader()
        let appElement = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(appElement, 0.5)

        guard let focused = reader.elementAttribute(kAXFocusedWindowAttribute as CFString, from: appElement) else {
            return FullscreenAXProbe(verdict: .windowed, overlayWindowID: nil)
        }
        _ = AXUIElementSetMessagingTimeout(focused, 0.5)

        let role = reader.stringAttribute(kAXRoleAttribute as CFString, from: focused, maxAttempts: 1)
        let isAXFullscreen = reader.boolAttribute("AXFullScreen" as CFString, from: focused, maxAttempts: 1) ?? false
        // AX 창 위치와 대상 화면 프레임은 모두 주 화면 왼쪽 위 원점의 Quartz 좌표 사용.
        let windowFrame = reader.frame(of: focused, maxAttempts: 1)
        // 네이티브 전체 화면은 AX 속성으로 판정하므로 CG 레이어 조회 생략.
        let cgWindowID = isAXFullscreen ? nil : reader.cgWindowID(for: focused, maxAttempts: 1)
        let windowLayer = cgWindowID.flatMap(Self.cgWindowLayer(of:))

        let verdict = FullscreenWindowClassifier.classify(
            role: role,
            isAXFullscreen: isAXFullscreen,
            windowFrame: windowFrame,
            windowLayer: windowLayer,
            screenCGFrame: screenCGFrame
        )
        return FullscreenAXProbe(
            verdict: verdict,
            overlayWindowID: verdict == .fullscreen && !isAXFullscreen ? cgWindowID : nil
        )
    }

    nonisolated private static func cgWindowLayer(of windowID: CGWindowID) -> Int? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
            let info = list.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID })
        else { return nil }
        return (info[kCGWindowLayer as String] as? NSNumber)?.intValue
    }

    /// 포커스가 다른 화면에 있으면 현재 화면의 Space 유형을 조회. SkyLight 조회 실패는 판정 보류를 뜻함.
    private func fullscreenVerdictFromSpaceLayout() -> Bool? {
        guard let screen = currentScreen,
            let uuid = DisplayIdentity.uuidString(for: screen),
            let layout = ManagedSpaceLayoutReader.layout(forDisplayUUID: uuid)
        else { return nil }
        return layout.fullscreenSpaceIDs.contains(layout.currentSpaceID)
    }
}
