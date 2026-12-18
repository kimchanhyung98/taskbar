import AppKit
import SwiftUI

struct TaskbarSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    let coordinator: SettingsCoordinator
    @State private var presentedAlert: SettingsAlert?
    @State private var heightToken: UInt64?
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            SettingsSection(title: String(localized: "Appearance and Visibility")) {
                SettingsRow(title: String(localized: "Taskbar alignment")) {
                    Picker(
                        String(localized: "Taskbar alignment"),
                        selection: Binding(get: { store.taskbarAlignment }, set: store.setTaskbarAlignment)
                    ) {
                        Text("Left").tag(TaskbarAlignment.left)
                        Text("Center").tag(TaskbarAlignment.center)
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                SettingsDivider()
                SettingsRow(title: String(localized: "Taskbar Size")) {
                    SettingsSlider(
                        title: String(localized: "Taskbar Size"),
                        value: Binding(
                            get: { Double(store.dockPanelHeight.points) },
                            set: { coordinator.setTaskbarHeight(DockPanelHeight(clamping: $0), token: heightToken) }
                        ),
                        bounds: Double(DockPanelHeight.minimum)...Double(DockPanelHeight.maximum),
                        valueText: "\(Int(store.dockPanelHeight.points)) pt",
                        onEditingChanged: { editing in
                            if editing {
                                heightToken = coordinator.beginTaskbarHeightEditing()
                            } else {
                                coordinator.endTaskbarHeightEditing(token: heightToken)
                                heightToken = nil
                            }
                        }
                    )
                }
                SettingsDivider()
                IntegerSettingRow(
                    title: String(localized: "Taskbar transparency"),
                    value: store.taskbarTransparency,
                    bounds: 0...100,
                    unit: "%",
                    set: store.setTaskbarTransparency
                )
                SettingsDivider()
                WakeDelayRow(
                    title: String(localized: "Auto-hide reveal delay"),
                    delay: store.edgeAutoHideDelay,
                    set: store.setEdgeAutoHideDelay
                )
                SettingsDivider()
                SettingsRow(title: String(localized: "Toggle auto-hide shortcut")) { hotKeyControls }
            }
            SettingsSection(title: String(localized: "Window Buttons")) {
                SettingsRow(
                    title: String(localized: "Combine taskbar buttons"),
                    detail: store.taskbarCombineMode == .always
                        ? String(
                            localized:
                                "When windows are always combined, you can’t show titles or arrange buttons side by side."
                        ) : nil
                ) {
                    Picker(
                        String(localized: "Combine taskbar buttons"),
                        selection: Binding(get: { store.taskbarCombineMode }, set: store.setTaskbarCombineMode)
                    ) {
                        Text("Always combine").tag(TaskbarCombineMode.always)
                        Text("When the taskbar is full").tag(TaskbarCombineMode.whenFull)
                        Text("Never combine").tag(TaskbarCombineMode.never)
                    }
                    .pickerStyle(.menu).labelsHidden()
                }
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Keep windows from the same app together"),
                    detail: store.taskbarCombineMode == .always
                        ? nil : String(localized: "Place separate buttons for the same app next to each other."),
                    isOn: Binding(get: { store.groupTasksByApp }, set: store.setGroupTasksByApp)
                ).disabled(store.taskbarCombineMode == .always)
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Show task titles"),
                    detail: store.taskbarCombineMode != .always && !store.showsTaskTitles
                        ? String(localized: "Show titles to adjust the button width and font size.") : nil,
                    isOn: Binding(
                        get: { store.taskbarCombineMode != .always && store.showsTaskTitles },
                        set: store.setShowsTaskTitles
                    )
                ).disabled(store.taskbarCombineMode == .always)
                SettingsDivider()
                SettingsRow(title: String(localized: "Task width")) {
                    HStack(spacing: 10) {
                        WindowLabelWidthSlider(width: store.windowLabelWidth, coordinator: coordinator)
                            .frame(width: 136)
                        SettingsValueText(
                            title: String(localized: "Task width"),
                            text: "\(Int(store.windowLabelWidth.points)) pt",
                            input: .init(
                                value: Double(store.windowLabelWidth.points),
                                bounds: Double(WindowLabelWidth.minimum)...Double(WindowLabelWidth.maximum),
                                set: { coordinator.setWindowLabelWidth(WindowLabelWidth(clamping: $0)) }
                            )
                        )
                    }
                }
                .disabled(store.taskbarCombineMode == .always || !store.showsTaskTitles)
                SettingsDivider()
                IntegerSettingRow(
                    title: String(localized: "Title font size"),
                    value: store.titleFontSize,
                    bounds: 10...16,
                    unit: "pt",
                    set: store.setTitleFontSize
                ).disabled(store.taskbarCombineMode == .always || !store.showsTaskTitles)
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Mark minimized and hidden windows"),
                    isOn: Binding(get: { store.marksWindowState }, set: store.setMarksWindowState)
                )
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Minimize the front window when its button is clicked"),
                    detail: store.minimizesFrontWindowOnClick
                        ? nil : String(localized: "Clicking brings the window to the front without minimizing it."),
                    isOn: Binding(
                        get: { store.minimizesFrontWindowOnClick },
                        set: store.setMinimizesFrontWindowOnClick
                    )
                )
                SettingsDivider()
                SettingsRow(title: String(localized: "When window buttons don’t fit")) {
                    Picker(
                        String(localized: "When window buttons don’t fit"),
                        selection: Binding(get: { store.taskbarOverflowMode }, set: store.setTaskbarOverflowMode)
                    ) {
                        ForEach(TaskbarOverflowMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
                SettingsDivider()
                SettingsRow(
                    title: String(localized: "Mouse wheel scroll speed"),
                    detail: String(
                        localized:
                            "Applies only to mouse wheels that scroll in steps, not to trackpads or smooth scrolling."
                    )
                ) {
                    Picker(
                        String(localized: "Mouse wheel scroll speed"),
                        selection: Binding(get: { store.stripWheelSpeed }, set: store.setStripWheelSpeed)
                    ) {
                        ForEach(StripWheelSpeed.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    .pickerStyle(.segmented).labelsHidden()
                }
            }
            SettingsSection(title: String(localized: "Previews and Notifications")) {
                WindowPreviewSettingsRow(store: store)
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Show app badges"),
                    isOn: Binding(get: { store.showsBadges }, set: store.setShowsBadges)
                )
                SettingsDivider()
                SettingsToggle(
                    title: String(localized: "Highlight apps when badges appear or increase"),
                    detail: store.showsBadges
                        ? nil : String(localized: "Apps can still be highlighted when badges are hidden."),
                    isOn: Binding(get: { store.badgeAttentionEnabled }, set: store.setBadgeAttentionEnabled)
                )
            }
        }
        .onDisappear {
            coordinator.endTaskbarHeightEditing(token: heightToken)
            heightToken = nil
        }
        .alert(item: $presentedAlert) {
            Alert(title: Text($0.title), message: Text($0.message), dismissButton: .default(Text("OK")))
        }
    }
    @ViewBuilder
    private var hotKeyControls: some View {
        HStack(spacing: 8) {
            if store.edgeToggleShortcut != nil {
                Button("Reset to Default") { applyShortcut(nil) }.buttonStyle(SettingsButtonStyle(small: true))
            }
            HotKeyRecorder(
                currentGlyphs: store.edgeToggleShortcut?.glyphs
                    ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs,
                onRecord: { applyShortcut($0) },
                onRejectKey: {
                    presentedAlert = SettingsAlert(
                        title: String(localized: "Can’t Use This Shortcut"),
                        message: String(localized: "This key can’t be used as the shortcut key.")
                    )
                },
                onRecordingChange: coordinator.setHotKeyRecording
            )
            .fixedSize()
        }
    }

    /// 단축키 변경을 조정자에 위임하고 거절·등록 실패 시 기존 단축키 유지 안내.
    private func applyShortcut(_ stored: StoredHotKeyShortcut?) {
        if case .failure(let error) = coordinator.applyEdgeToggleShortcut(stored) {
            presentedAlert = SettingsAlert(
                hotKeyError: error,
                attemptedGlyphs: stored?.glyphs ?? GlobalHotKeyShortcut.edgeAutoHideMode.displayGlyphs
            )
        }
    }

}

private struct WindowPreviewSettingsRow: View {
    @ObservedObject var store: AppSettingsStore
    @State private var hasScreenRecordingAccess = false
    @State private var hasRequestedAccess = false
    @State private var showsSettingsInstructions = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsToggle(
                title: String(localized: "Show window previews"),
                detail: previewDetail,
                isOn: Binding(get: { store.windowPreviewsEnabled }, set: store.setWindowPreviewsEnabled)
            )
            SettingsDivider()
            SettingsRow(
                title: String(localized: "Preview layout"),
                detail: store.windowPreviewsEnabled
                    ? String(localized: "Show up to three windows side by side or one window at a time.") : nil
            ) {
                Picker(
                    String(localized: "Preview layout"),
                    selection: Binding(get: { store.windowPreviewLayout }, set: store.setWindowPreviewLayout)
                ) {
                    ForEach(WindowPreviewLayout.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented).labelsHidden()
            }.disabled(!store.windowPreviewsEnabled)
            if #available(macOS 14.0, *), store.windowPreviewsEnabled {
                SettingsDivider()
                SettingsBanner {
                    if hasScreenRecordingAccess {
                        SettingsPill(text: String(localized: "Screen recording access is allowed."), isPositive: true)
                    } else {
                        SettingsPill(
                            text: hasRequestedAccess
                                ? String(
                                    localized:
                                        "To see thumbnails, allow Taskbar to record the screen in System Settings."
                                )
                                : String(localized: "Allow screen recording to show window thumbnails."),
                            isPositive: false
                        )
                        Spacer(minLength: 8)
                        if !hasRequestedAccess {
                            Button("Allow Screen Recording…", action: requestScreenRecordingAccess)
                                .buttonStyle(SettingsButtonStyle(kind: .primary, small: true))
                        }
                        Button("Open System Settings", action: openScreenRecordingSettings)
                            .buttonStyle(SettingsButtonStyle(small: true))
                    }
                }
            }
        }
        .onAppear(perform: refreshScreenRecordingAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshScreenRecordingAccess()
        }
    }

    private var previewDetail: String {
        guard #available(macOS 14.0, *) else {
            return String(
                localized:
                    "Thumbnails require macOS 14 or later. This Mac shows the app icon, title, and close button instead."
            )
        }
        guard store.windowPreviewsEnabled, !hasScreenRecordingAccess else {
            return String(localized: "Show a preview when you hover over a window’s taskbar button.")
        }
        var lines = [
            String(localized: "Without screen recording access, you can still see window titles and close windows."),
            String(localized: "If thumbnails still don’t appear after you allow access, quit and reopen Taskbar."),
        ]
        if showsSettingsInstructions {
            lines.append(String(localized: "Open System Settings and go to Privacy & Security > Screen Recording."))
        }
        return lines.joined(separator: " ")
    }

    private func refreshScreenRecordingAccess() {
        guard #available(macOS 14.0, *) else { return }
        hasScreenRecordingAccess = WindowPreviewCapture.isPermitted
    }

    /// 권한 요청은 이 버튼에서만 실행하며 토글·화면 진입·호버에서는 요청하지 않음.
    private func requestScreenRecordingAccess() {
        hasRequestedAccess = true
        if !WindowPreviewCapture.isPermitted { _ = CGRequestScreenCaptureAccess() }
        refreshScreenRecordingAccess()
    }

    private func openScreenRecordingSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
        else { return }
        showsSettingsInstructions = !NSWorkspace.shared.open(url)
    }
}

/// 슬라이더 입력을 정수 단계로 맞추고 단위를 별도 표시하는 설정 행.
struct IntegerSettingRow: View {
    let title: String
    let value: Int
    let bounds: ClosedRange<Int>
    var unit = ""
    let set: (Int) -> Void

    var body: some View {
        SettingsRow(title: title) {
            SettingsSlider(
                title: title,
                value: Binding(get: { Double(value) }, set: { set(Int($0.rounded())) }),
                bounds: Double(bounds.lowerBound)...Double(bounds.upperBound),
                valueText: unit.isEmpty ? "\(value)" : "\(value) \(unit)"
            )
        }
    }
}

/// 항상·안 함을 포함한 지연 단계를 저장값과 표시 이름에 연결.
struct WakeDelayRow: View {
    let title: String
    let delay: Double
    let set: (Double) -> Void

    var body: some View {
        let index = AppSettingsStore.sliderIndexFromDelay(delay)
        SettingsRow(
            title: title,
            detail: String(
                localized:
                    "How long to wait before showing the taskbar when the pointer reaches the bottom of the screen."
            )
        ) {
            SettingsSlider(
                title: title,
                value: Binding(
                    get: { Double(index) },
                    set: { set(AppSettingsStore.delayFromSliderIndex(Int($0.rounded()))) }
                ),
                bounds: 0...Double(AppSettingsStore.sliderIndexMax),
                valueText: AutoHideToggleMenuModel.delayDisplayName(sliderIndex: index),
                valueInput: .init(
                    value: delay,
                    bounds: AppSettingsStore.finiteDelayMin...AppSettingsStore.finiteDelayMax,
                    step: AppSettingsStore.delayStep,
                    set: set
                )
            )
        }
    }
}
