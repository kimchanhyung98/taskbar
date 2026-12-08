import AppKit
import SwiftUI

/// 화면 높이가 부족할 때만 내용을 스크롤하는 권한 안내와 같은 구조.
struct WelcomeGuideWindowContent: View {
    var initialTheme: TaskbarTheme?
    var showsDockRecommendations = true
    let onApply: (WelcomeGuideSelection) -> Void
    let onDismiss: () -> Void

    var body: some View {
        ScrollView(.vertical) {
            WelcomeGuideView(
                initialTheme: initialTheme,
                showsDockRecommendations: showsDockRecommendations,
                onApply: onApply,
                onDismiss: onDismiss
            )
        }
        .frame(width: WelcomeGuideView.contentWidth)
    }
}

/// 첫 실행에서 작업표시줄 테마를 고르고, 사용 가능한 시스템 Dock 설정을 함께 적용.
struct WelcomeGuideView: View {
    let showsDockRecommendations: Bool
    let onApply: (WelcomeGuideSelection) -> Void
    let onDismiss: () -> Void

    @State private var selection: WelcomeGuideSelection
    @State private var showsThemeConfirmation = false

    /// 권한 안내와 같은 너비를 사용하고 콘텐츠로 높이만 측정.
    static let contentWidth: CGFloat = 520

    init(
        initialTheme: TaskbarTheme? = nil,
        showsDockRecommendations: Bool = true,
        onApply: @escaping (WelcomeGuideSelection) -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.showsDockRecommendations = showsDockRecommendations
        self.onApply = onApply
        self.onDismiss = onDismiss
        _selection = State(
            initialValue: WelcomeGuideSelection(
                initialTheme: initialTheme,
                showsDockRecommendations: showsDockRecommendations
            )
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if let theme = Binding($selection.theme) {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Taskbar theme")
                        .font(.title2.weight(.semibold))
                    Picker("Taskbar theme", selection: theme) {
                        ForEach(TaskbarTheme.allCases, id: \.self) { theme in
                            Text(verbatim: theme.displayName).tag(theme)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    Text(verbatim: theme.wrappedValue.layoutDescription)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if showsDockRecommendations {
                options
                comeBackNote
            }

            Divider()

            HStack(spacing: 8) {
                if showsDockRecommendations {
                    let changesDock =
                        selection.hidesDock || selection.usesScaleMinimizeEffect || selection.minimizesIntoAppIcon
                    Text("The screen will flash once when you apply this.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .opacity(changesDock ? 1 : 0)
                        .accessibilityHidden(!changesDock)
                }
                Spacer()
                Button("Not Now") { onDismiss() }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
                Button(
                    selection.theme == nil
                        ? String(localized: "Apply Recommended Settings") : String(localized: "Apply")
                ) {
                    // Windows 구성은 확인 후 테마와 Dock 옵션을 함께 적용.
                    if selection.requiresThemeResetConfirmation {
                        showsThemeConfirmation = true
                    } else {
                        onApply(selection)
                    }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(selection.isEmpty)
                .fixedSize()
            }
        }
        .padding(28)
        .frame(width: Self.contentWidth, alignment: .leading)
        .confirmationDialog(
            selection.theme?.resetConfirmationTitle ?? "",
            isPresented: $showsThemeConfirmation,
            titleVisibility: .visible,
            presenting: selection.theme
        ) { _ in
            Button("Apply", role: .destructive) { onApply(selection) }
        } message: { theme in
            Text(theme.resetConfirmationMessage)
        }
    }

    private var options: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recommended Dock Settings")
                .font(selection.theme == nil ? .title2.weight(.semibold) : .headline)
            Toggle("Hide the Dock (auto-hide, and don’t wake it at the bottom edge)", isOn: $selection.hidesDock)
            Toggle("Use the scale effect when minimizing", isOn: $selection.usesScaleMinimizeEffect)
            Toggle("Minimize windows into their app icon", isOn: $selection.minimizesIntoAppIcon)
        }
    }

    /// Dock을 다시 표시하는 macOS 단축키 안내.
    /// 창 높이를 유지하기 위해 Dock 숨김을 해제해도 안내는 흐리게 표시.
    /// ⌥⌘D는 시스템 단축키이므로 앱 단축키로 등록하지 않음.
    private var comeBackNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Want the Dock back?")
                .font(.callout.weight(.semibold))
            Text("Press ⌥⌘D to show or hide the Dock. You can also change this in Settings.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(.secondary)
        }
        .opacity(selection.hidesDock ? 1 : 0.4)
    }
}
