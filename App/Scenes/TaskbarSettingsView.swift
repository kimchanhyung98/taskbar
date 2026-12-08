import AppKit
import SwiftUI

struct TaskbarSettingsPane: View {
    @ObservedObject var store: AppSettingsStore
    let coordinator: SettingsCoordinator
    @State private var presentedAlert: SettingsAlert?
    @State private var heightToken: UInt64?
    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            SettingsSection(title: String(localized: "Taskbar Appearance")) {
                SettingsPicker(
                    String(localized: "Taskbar alignment"),
                    selection: Binding(get: { store.taskbarAlignment }, set: store.setTaskbarAlignment)
                ) {
                    Text("Left").tag(TaskbarAlignment.left)
                    Text("Center").tag(TaskbarAlignment.center)
                }
                Divider()
                HStack {
                    Text("Taskbar Size")
                    Spacer()
                    Slider(
                        value: Binding(
                            get: { Double(store.dockPanelHeight.points) },
                            set: { coordinator.setTaskbarHeight(DockPanelHeight(clamping: $0), token: heightToken) }
                        ),
                        in: Double(DockPanelHeight.minimum)...Double(DockPanelHeight.maximum),
                        step: 1,
                        onEditingChanged: { editing in
                            if editing {
                                heightToken = coordinator.beginTaskbarHeightEditing()
                            } else {
                                coordinator.endTaskbarHeightEditing(token: heightToken)
                                heightToken = nil
                            }
                        }
                    ).frame(width: 130).accessibilityLabel(Text("Taskbar Size"))
                    Text(verbatim: "\(Int(store.dockPanelHeight.points)) pt").monospacedDigit().frame(
                        width: 52,
                        alignment: .trailing
                    )
                }
                Divider()
                IntegerSettingRow(
                    title: String(localized: "Taskbar transparency"),
                    value: store.taskbarTransparency,
                    bounds: 0...100,
                    unit: "%",
                    set: store.setTaskbarTransparency
                )
            }
            SettingsSection(title: String(localized: "Visibility")) {
                WakeDelayRow(
                    title: String(localized: "Taskbar wake delay"),
                    delay: store.edgeAutoHideDelay,
                    set: store.setEdgeAutoHideDelay
                )
                Divider()
                HStack {
                    Text("Show/hide taskbar")
                    Spacer()
                    hotKeyControls
                }
            }
            SettingsSection(title: String(localized: "Window Buttons")) {
                SettingsPicker(
                    String(localized: "Combine taskbar buttons"),
                    selection: Binding(get: { store.taskbarCombineMode }, set: store.setTaskbarCombineMode)
                ) {
                    Text("Always combine").tag(TaskbarCombineMode.always)
                    Text("When the taskbar is full").tag(TaskbarCombineMode.whenFull)
                    Text("Never combine").tag(TaskbarCombineMode.never)
                }
                SettingsToggle(
                    title: String(localized: "Keep windows from the same app together"),
                    isOn: Binding(get: { store.groupTasksByApp }, set: store.setGroupTasksByApp)
                ).disabled(store.taskbarCombineMode == .always)
                Divider()
                SettingsToggle(
                    title: String(localized: "Show task titles"),
                    isOn: Binding(
                        get: { store.taskbarCombineMode != .always && store.showsTaskTitles },
                        set: store.setShowsTaskTitles
                    )
                ).disabled(store.taskbarCombineMode == .always)
                HStack {
                    Text("Task width")
                    Spacer()
                    WindowLabelWidthSlider(width: store.windowLabelWidth, coordinator: coordinator).frame(width: 130)
                    Text(verbatim: "\(Int(store.windowLabelWidth.points)) pt").monospacedDigit().frame(
                        width: 52,
                        alignment: .trailing
                    )
                }
                .disabled(store.taskbarCombineMode == .always || !store.showsTaskTitles)
                IntegerSettingRow(
                    title: String(localized: "Title font size"),
                    value: store.titleFontSize,
                    bounds: 10...16,
                    unit: "pt",
                    set: store.setTitleFontSize
                ).disabled(store.taskbarCombineMode == .always || !store.showsTaskTitles)
                SettingsToggle(
                    title: String(localized: "Mark minimized and hidden windows"),
                    isOn: Binding(get: { store.marksWindowState }, set: store.setMarksWindowState)
                )
                Divider()
                SettingsPicker(
                    String(localized: "When tasks don’t fit"),
                    selection: Binding(get: { store.taskbarOverflowMode }, set: store.setTaskbarOverflowMode)
                ) {
                    ForEach(TaskbarOverflowMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            SettingsSection(title: String(localized: "Previews")) { WindowPreviewSettingsRow(store: store) }
            SettingsSection(title: String(localized: "Notifications")) {
                SettingsToggle(
                    title: String(localized: "Show app badges"),
                    isOn: Binding(get: { store.showsBadges }, set: store.setShowsBadges)
                )
                Divider()
                SettingsToggle(
                    title: String(localized: "Highlight apps when badges appear or increase"),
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
        HStack(spacing: 10) {
            if store.edgeToggleShortcut != nil {
                Button("Reset to Default") { applyShortcut(nil) }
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
        VStack(alignment: .leading, spacing: 8) {
            SettingsToggle(
                title: String(localized: "Show window previews"),
                help: previewHelp,
                isOn: Binding(get: { store.windowPreviewsEnabled }, set: store.setWindowPreviewsEnabled)
            )
            if #available(macOS 14.0, *), store.windowPreviewsEnabled {
                if hasScreenRecordingAccess {
                    Label("Screen recording access is allowed.", systemImage: "checkmark.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Allow screen recording to show window thumbnails.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack {
                        if !hasRequestedAccess {
                            Button("Allow Screen Recording…", action: requestScreenRecordingAccess)
                        }
                        Button("Open System Settings", action: openScreenRecordingSettings)
                    }
                    if hasRequestedAccess {
                        Text("Enable Taskbar in System Settings to use window previews.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("After allowing access, quit and reopen Taskbar if previews are still unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if showsSettingsInstructions {
                        Text("Open System Settings and go to Privacy & Security > Screen Recording.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .onAppear(perform: refreshScreenRecordingAccess)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            refreshScreenRecordingAccess()
        }
    }

    private var previewHelp: String {
        if #available(macOS 14.0, *) {
            return String(localized: "Show a preview when you hover over a window’s taskbar button.")
        }
        return String(
            localized:
                "Thumbnails require macOS 14 or later. This Mac shows the app icon, title, and close button instead."
        )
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
        HStack {
            Text(title)
            Spacer()
            Slider(
                value: Binding(get: { Double(value) }, set: { set(Int($0.rounded())) }),
                in: Double(bounds.lowerBound)...Double(bounds.upperBound),
                step: 1
            )
            .frame(width: 130)
            .accessibilityLabel(Text(title))
            Text(verbatim: unit.isEmpty ? "\(value)" : "\(value) \(unit)")
                .monospacedDigit()
                .frame(minWidth: 56, alignment: .trailing)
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
        HStack {
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer()
            Slider(
                value: Binding(
                    get: { Double(index) },
                    set: { set(AppSettingsStore.delayFromSliderIndex(Int($0.rounded()))) }
                ),
                in: 0...Double(AppSettingsStore.sliderIndexMax),
                step: 1
            )
            .frame(width: 130)
            .accessibilityLabel(Text(title))
            .accessibilityValue(Text(AutoHideToggleMenuModel.delayDisplayName(sliderIndex: index)))
            Text(AutoHideToggleMenuModel.delayDisplayName(sliderIndex: index))
                .frame(minWidth: 90, alignment: .trailing)
        }
    }
}
