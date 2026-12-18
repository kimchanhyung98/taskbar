import AppKit
import ApplicationServices
import Foundation

@MainActor
enum DiagnosticSnapshotCollector {
    /// 메인 액터에서 표시 상태를 캡처하고 백그라운드 AX 재조회 후 현재 목록과 대조해 로컬 보고서 생성.
    static func collect(
        runtime: AppRuntime,
        orchestrator: TaskbarScreenOrchestrator?,
        store: AppSettingsStore,
        kept: KeptAppStore,
        appVersion: String?,
        includeTitles: Bool,
        completion: @escaping (String) -> Void
    ) {
        let at = Date()
        let tracked = runtime.diagnosticApps()
        let admissions = runtime.diagnosticAdmissions
        var apps = tracked
        let trackedPIDs = Set(tracked.map(\.pid))
        // 추적에 등록되지 않은 일반 앱도 포함해 누락과 적격 창 필터 결과 비교.
        for app in NSWorkspace.shared.runningApplications
        where app.activationPolicy == .regular
            && app.bundleIdentifier != DockWindowEligibilityPolicy.selfBundleIdentifier
            && !trackedPIDs.contains(app.processIdentifier)
        {
            apps.append(
                AppEntry(
                    pid: app.processIdentifier,
                    bundleIdentifier: app.bundleIdentifier,
                    appName: app.localizedName ?? "?",
                    activationPolicy: app.activationPolicy,
                    executablePath: app.executableURL?.path,
                    windowsByID: [:],
                    windowOrder: [],
                    isHidden: app.isHidden
                )
            )
        }
        let cg = AppTrackerCGWindowSnapshot.capture(includeDiagnosticDetails: true)
        let projections = StripProjectionRegistry.shared.snapshot()
        let history = DiagnosticVisibilityRecorder.shared.history.changes
        let basic = basicReport(appVersion: appVersion).text
        let settingLines = settingsLines(for: store, keptCount: kept.bundleIDs.count)
        var panelLines = NSScreen.screens.enumerated().map { index, screen in
            let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
            let builtIn = number.map { CGDisplayIsBuiltin(CGDirectDisplayID($0.uint32Value)) != 0 }
            return
                "display=\(DisplayIdentity.uuidString(for: screen) ?? "?") \(Int(screen.frame.width))x\(Int(screen.frame.height)) scale=\(screen.backingScaleFactor) builtIn=\(DiagnosticText.flag(builtIn)) main=\(index == 0) visibleInsetBottom=\(Int(screen.visibleFrame.minY - screen.frame.minY))"
        }
        panelLines += (orchestrator?.units ?? []).map { unit in
            let panel = unit.coordinator
            let screen = panel.currentScreen
            let size =
                screen.map { "\(Int($0.frame.width))x\(Int($0.frame.height)) main=\($0 == NSScreen.screens.first)" }
                ?? "?"
            return
                "unit=\(panel.stripSurfaceID) screen=\(screen.flatMap(DisplayIdentity.uuidString(for:)) ?? "?") \(size) visible=\(panel.panelsAreVisible) reasons=\(DiagnosticVisibilityHistory.reasonNames(panel.visibilityState.hideReasons)) fullscreen=\(DiagnosticText.flag(panel.diagnosticFullscreenVerdict)) source=\(panel.diagnosticFullscreenSource)"
        }
        panelLines.append("Recent visibility changes (last 40):")
        panelLines += history.map {
            "  at=\($0.at.timeIntervalSince1970) unit=\($0.unit) screen=\($0.screen) visible=\($0.visible) reasons=\($0.reasons) source=\($0.source)"
        }
        let keptIDs = Set(kept.bundleIDs)
        let capturedApps = apps
        let capturedPanels = panelLines
        // 완료 콜백은 큐를 건너 전달하되 메인 액터에서만 호출.
        let deliver: @MainActor @Sendable (String) -> Void = { completion($0) }
        // 외부 앱의 AX 응답 대기와 보고서 문자열 조립은 UI 이벤트 경로에서 분리.
        AppRuntime.actionQueue.async {
            let recentIssues = IssueLog.shared.reportLines()
            let permissionLines = [
                "accessibility=\(AXIsProcessTrusted())"
            ]
            let reader = AXWindowReader()
            let rereads = capturedApps.map { app in
                (app.pid, Date(), reader.inventoryWindows(forPID: app.pid, messagingTimeout: 0.1))
            }
            DispatchQueue.main.async {
                let after = Dictionary(uniqueKeysWithValues: runtime.diagnosticApps().map { ($0.pid, $0) })
                var blocks: [DiagnosticApplicationBlock] = []
                var extras: [String] = []
                var entriesByPID: [pid_t: [String]] = [:]
                var representedByPID: [pid_t: [String: [String]]] = [:]
                var duplicatesByPID: [pid_t: Set<UInt32>] = [:]
                for (surface, record) in projections.sorted(by: { $0.key < $1.key }) {
                    extras.append("unit=\(surface) display=\(record.displayUUID ?? "?")")
                    for (position, bundleID) in record.projection.pinnedBundleIDs.enumerated() {
                        let line =
                            "unit=\(surface) position=\(position) kind=pinnedApp bundle=\(DiagnosticText.clean(bundleID))"
                        if let pid = capturedApps.first(where: { $0.bundleIdentifier == bundleID })?.pid {
                            entriesByPID[pid, default: []].append(line)
                        } else {
                            extras.append(line)
                        }
                    }
                    var windowIDsByPID: [pid_t: Set<UInt32>] = [:]
                    let positions = record.taskPositions()
                    for item in record.projection.tasks {
                        guard let position = positions[item.id] else { continue }
                        let bundleID = DiagnosticText.clean(item.bundleIdentifier ?? "?")
                        let line =
                            "unit=\(surface) position=\(position) kind=task bundle=\(bundleID) token=\(item.id) cgID=\(item.cgWindowID.map(String.init) ?? "?") min=\(DiagnosticText.flag(item.status == WindowStatus.minimized.rawValue))"
                        entriesByPID[item.pid, default: []].append(line)
                        representedByPID[item.pid, default: [:]][item.id, default: []].append("\(surface):\(position)")
                        if let id = item.cgWindowID, !windowIDsByPID[item.pid, default: []].insert(id).inserted {
                            duplicatesByPID[item.pid, default: []].insert(id)
                        }
                    }
                }
                for app in capturedApps {
                    let bid = app.bundleIdentifier
                    let reread = rereads.first { $0.0 == app.pid }!
                    let result = reread.2
                    let windows = result.windowsOrEmpty
                    let admission =
                        admissions[app.pid].map {
                            "\($0.verdict) source=\($0.source) at=\($0.at.timeIntervalSince1970)"
                        } ?? "not recorded"
                    let header =
                        "app=\(DiagnosticText.clean(app.appName)) bundle=\(DiagnosticText.clean(bid ?? "?")) pid=\(app.pid) policy=\(policyName(app.activationPolicy)) hidden=\(app.isHidden) finder=\(FinderWindowRules.isFinder(bundleIdentifier: bid)) kept=\(bid.map(keptIDs.contains) ?? false) admission: \(admission) F1 sampledAt=\(at.timeIntervalSince1970)"
                    let seats = app.windowOrder.compactMap { app.windowsByID[$0] }.map { seat in
                        let location =
                            representedByPID[app.pid]?[seat.token]?.joined(separator: ",")
                            ?? projections.sorted(by: { $0.key < $1.key }).map { surface, record in
                                surface + ":"
                                    + StripProjectionRegistry.exclusion(
                                        token: seat.token,
                                        cgID: seat.cgWindowID,
                                        bundleID: bid,
                                        in: record.projection
                                    )
                            }.joined(separator: ",")
                        let presence: Bool? = cg.captureFailed ? nil : cg.layerByWindowID[seat.cgWindowID] != nil
                        return DiagnosticInventorySeat(
                            identity: identity(seat),
                            title: seat.title,
                            retention:
                                "everSeenVisible=\(seat.everSeenVisible) minAbsentAge=\(seat.minAbsentSince.map { String(at.timeIntervalSince($0)) } ?? "none") absentProbe=\(seat.absentProbe != nil) display=\(seat.displayUUID.map { String($0.prefix(8)) } ?? "?") age=\(at.timeIntervalSince(seat.createdAt)) CGpresent=\(DiagnosticText.flag(presence)) onScreen=\(DiagnosticText.flag(cg.captureFailed ? nil : cg.diagnosticOnScreenWindowIDs.contains(seat.cgWindowID))) shadowPool=\(app.shadowTabCgIDs.contains(seat.cgWindowID))",
                            placement: location.isEmpty ? "unknown" : location,
                            titleRules: titleRules(seat.title)
                        )
                    }
                    let eligibilityApp = AppTrackerWindowEligibility.Application(
                        bundleIdentifier: bid,
                        appName: app.appName,
                        activationPolicy: app.activationPolicy,
                        executablePath: app.executablePath
                    )
                    let readWindows = windows.map { window in
                        DiagnosticReadWindow(
                            cgID: window.cgWindowID,
                            title: window.titleRead == .empty ? "" : window.title,
                            role: window.role,
                            subrole: window.subrole,
                            size: window.bounds.map { "\($0.width)x\($0.height)" },
                            onScreen: cg.captureFailed
                                ? nil : window.cgWindowID.map(cg.diagnosticOnScreenWindowIDs.contains),
                            layer: window.cgWindowID.flatMap { cg.layerByWindowID[$0] },
                            minimized: window.isMinimizedRead,
                            verdict: AppTrackerWindowEligibility().verdict(
                                title: window.title,
                                role: window.role,
                                subrole: window.subrole,
                                bounds: window.bounds,
                                alpha: window.cgWindowID.flatMap { cg.alphaByWindowID[$0] },
                                isMinimized: window.isMinimized,
                                isBelowNormalLayer: window.cgWindowID.map(cg.belowNormalLayerWindowIDs.contains)
                                    ?? false,
                                application: eligibilityApp
                            ).rawValue,
                            titleRules: titleRules(window.title)
                        )
                    }
                    let error: Int32?
                    if case .unread(let code) = result { error = code.rawValue } else { error = nil }
                    blocks.append(
                        DiagnosticInventoryApplication(
                            header: header,
                            seats: seats,
                            after: after[app.pid]?.windowOrder.compactMap { after[app.pid]?.windowsByID[$0] }.map(
                                identity
                            ) ?? [],
                            readAt: reread.1,
                            readError: error,
                            windows: readWindows,
                            cgOnlyIDs: (cg.windowIDsByPID[app.pid] ?? []).subtracting(windows.compactMap(\.cgWindowID))
                                .sorted(),
                            stripEntries: entriesByPID[app.pid] ?? [],
                            duplicateStripIDs: (duplicatesByPID[app.pid] ?? []).sorted(),
                            cgReadFailed: cg.captureFailed
                        )
                        .block(includeTitles: includeTitles)
                    )
                }
                let report = DiagnosticSnapshotReport(
                    basic: basic,
                    permissions: permissionLines,
                    settings: settingLines,
                    panels: capturedPanels,
                    applications: blocks,
                    stripExtras: extras,
                    recentIssues: recentIssues
                )
                AppRuntime.actionQueue.async {
                    let text = report.text
                    DispatchQueue.main.async { deliver(text) }
                }
            }
        }
    }

    static func settingsLines(for store: AppSettingsStore, keptCount: Int) -> [String] {
        let placement = store.taskbarScreenPlacement.mode.rawValue
        return [
            "placement=\(placement) autoHide=\(store.edgeAutoHideEnabled) wakeDelay=\(store.edgeAutoHideDelay)",
            "desktopScope=\(store.taskbarDesktopScope.rawValue) groupTasksByApp=\(store.groupTasksByApp)",
            "displayButtons=\(store.displayButtonScope.rawValue) combine=\(store.taskbarCombineMode.rawValue) alignment=\(store.taskbarAlignment.rawValue)",
            "height=\(store.dockPanelHeight.points) taskWidth=\(store.windowLabelWidth.points) titleSize=\(store.titleFontSize) transparency=\(store.taskbarTransparency)",
            "showsTaskTitles=\(store.showsTaskTitles) overflow=\(store.taskbarOverflowMode.rawValue) windowPreviews=\(store.windowPreviewsEnabled)",
            "frontClickMinimizes=\(store.minimizesFrontWindowOnClick) wheelSpeed=\(store.stripWheelSpeed.rawValue) pinnedAppOrderLocked=\(store.pinnedAppOrderLocked)",
            "customized=\(store.isThemeCustomized) glass=\(store.usesGlassBackground) badges=\(store.showsBadges) badgeAttention=\(store.badgeAttentionEnabled)",
            "windowLift=\(store.windowLiftEnabled) generalWindowLift=\(store.generalWindowLiftEnabled) fullscreenIntent=\(store.fullscreenIntentEnabled)",
            "theme=\(store.theme.rawValue) scale=\(store.startMenuScale) fontSize=\(store.startMenuFontSize) columns=\(store.startMenuColumns) showRecent=\(store.showRecentApps) recentLimit=\(store.recentAppLimit) showFrequent=\(store.showFrequentApps)",
            "language=\(DiagnosticText.clean(Bundle.main.preferredLocalizations.first ?? "en")) selection=\(DiagnosticText.clean((CFPreferencesCopyAppValue("AppleLanguages" as CFString, kCFPreferencesCurrentApplication) as? [String])?.joined(separator: ",") ?? "system"))",
            "kept=\(keptCount)",
        ]
    }

    /// 재조회 동안 변할 수 있는 대표 CG ID·과거 ID·최소화 상태를 비교용으로 캡처.
    private static func identity(_ seat: WindowEntry) -> DiagnosticSeatIdentity {
        DiagnosticSeatIdentity(
            token: seat.token,
            cgID: seat.cgWindowID,
            formerCgIDs: seat.formerCgIDs,
            minimized: seat.isMinimized
        )
    }

    private static func policyName(_ policy: NSApplication.ActivationPolicy) -> String {
        switch policy {
        case .regular: return "regular"
        case .accessory: return "accessory"
        case .prohibited: return "prohibited"
        @unknown default: return "?"
        }
    }

    /// 원문 제목을 노출하지 않고 Finder 기본 제목·시스템 필터 조건의 일치 여부만 기록.
    private static func titleRules(_ title: String?) -> String {
        guard let title else { return "titleRules finderGeneric=? filtered=?" }
        return
            "titleRules finderGeneric=\(FinderWindowRules.matchesGenericTitle(title)) filtered=\(DockWindowEligibilityPolicy.matchesFilteredTitle(title))"
    }

    /// 현재 화면 모양·접근성·화면 크기를 진단 시점의 시스템 상태로 수집.
    private static func basicReport(appVersion: String?) -> DiagnosticReport {
        let workspace = NSWorkspace.shared
        let isDark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        return DiagnosticReport(
            appVersion: appVersion,
            systemVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            hardwareModel: hardwareModel(),
            language: Bundle.main.preferredLocalizations.first ?? "en",
            appearance: "\(isDark ? "dark" : "light") (\(NSApp.appearance == nil ? "follows system" : "fixed"))",
            reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
            increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
            displays: NSScreen.screens.map {
                "\(Int($0.frame.width))x\(Int($0.frame.height))@\(Int($0.backingScaleFactor))x"
            }
        )
    }

    /// sysctl의 크기 조회와 실제 읽기를 모두 확인하고 실패 시 모델 정보 생략.
    private static func hardwareModel() -> String? {
        var size = 0
        guard sysctlbyname("hw.model", nil, &size, nil, 0) == 0, size > 1 else { return nil }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("hw.model", &buffer, &size, nil, 0) == 0 else { return nil }
        return String(cString: buffer)
    }
}
