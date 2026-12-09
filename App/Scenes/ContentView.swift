import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme
    let snapshot: DockSnapshot
    let hasRequiredPermissions: Bool
    let observationStatusText: String
    let feedbackEntriesByWindowID: [String: IntentFeedbackState.Entry]
    let onToggle: (String) -> Void
    let onActivate: (String) -> Void
    let onMinimize: (String) -> Void
    let onHide: (String) -> Void
    let onClose: (String) -> Void

    private var stripItems: [StripItem] {
        StripItem.items(from: snapshot)
    }

    private var visibleStatusCount: Int {
        stripItems.filter { $0.status != WindowStatus.disappeared.rawValue }.count
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            LinearGradient(
                colors: [
                    Color(red: 0.09, green: 0.12, blue: 0.16),
                    Color(red: 0.14, green: 0.17, blue: 0.20),
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            VStack(alignment: .leading, spacing: 20) {
                Text("Debug Console")
                    .font(.system(size: 26, weight: .bold, design: .rounded))
                    .foregroundStyle(.white)

                Text(
                    "The taskbar shows the windows it can track. When individual Feishu windows can’t be identified, it shows one entry for the app."
                )
                .foregroundStyle(.white.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 18) {
                    summaryPill(label: String(localized: "Tracked"), value: "\(stripItems.count)")
                    summaryPill(label: String(localized: "Visible"), value: "\(visibleStatusCount)")
                    summaryPill(
                        label: String(localized: "Permissions"),
                        value: hasRequiredPermissions
                            ? String(localized: "Accessibility granted") : String(localized: "Window list only")
                    )
                    summaryPill(label: String(localized: "Startup"), value: observationStatusText)
                }

                if hasRequiredPermissions == false {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Accessibility permission is required.")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(
                            "The system window list still shows some windows. Without Accessibility permission, their titles, minimized state, and positions may be incomplete."
                        )
                        .foregroundStyle(.white.opacity(0.72))
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.yellow.opacity(0.16), in: RoundedRectangle(cornerRadius: 18))
                }

                Spacer(minLength: 0)

                if stripItems.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No windows tracked yet")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(
                            "Leave an app open and switch or move a window. It will appear in the taskbar when tracking updates."
                        )
                        .foregroundStyle(.white.opacity(0.72))
                    }
                    .frame(maxWidth: .infinity, minHeight: 180, alignment: .leading)
                }

                VStack(alignment: .leading, spacing: 14) {
                    Text("Taskbar")
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.78))

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(stripItems, id: \.id) { item in
                                taskStripChip(item)
                            }
                        }
                    }
                }
                .padding(18)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 28, style: .continuous)
                        .fill(Color.black.opacity(0.24))
                        .overlay(
                            RoundedRectangle(cornerRadius: 28, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 1)
                        )
                )
            }
            .padding(24)
        }
    }

    private func summaryPill(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label.uppercased())
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .foregroundStyle(.white.opacity(0.52))
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color.white.opacity(0.08), in: Capsule())
    }

    /// 상태 갱신 전에도 다음 클릭을 허용하고 대표 창의 실행 피드백 표시.
    @ViewBuilder
    private func taskStripChip(_ item: StripItem) -> some View {
        let feedback = feedbackEntriesByWindowID[item.actionWindowID]

        Group {
            if item.sameAppCardCount >= 2 {
                expandedTaskStripChip(item, feedback: feedback)
            } else {
                compactTaskStripChip(item, feedback: feedback)
            }
        }
        .help(item.title)
        .contextMenu {
            taskStripContextMenu(item)
        }
        .animation(.easeInOut(duration: 0.18), value: (item.sameAppCardCount >= 2))
    }

    /// 같은 앱의 여러 슬롯에 제목·상태·개별 동작을 함께 표시.
    private func expandedTaskStripChip(
        _ item: StripItem,
        feedback: IntentFeedbackState.Entry?
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                appIcon(for: item)
                Text(item.title)
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .transition(.opacity.combined(with: .move(edge: .trailing)))
            }

            HStack(spacing: 8) {
                Text(localizedStatus(item.status))
                    .font(.system(size: 11, weight: .bold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.78))
                if item.isAppLevelFallback {
                    Text("App")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(Color(red: 0.17, green: 0.22, blue: 0.18))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color(red: 0.77, green: 0.91, blue: 0.68), in: Capsule())
                }
            }

            if let feedback {
                HStack(spacing: 6) {
                    Circle()
                        .fill(feedbackColor(feedback))
                        .frame(width: 7, height: 7)
                    Text(feedbackText(feedback))
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundStyle(feedbackColor(feedback))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    feedbackColor(feedback).opacity(0.14),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            }

            HStack(spacing: 8) {
                actionButton(label: String(localized: "Activate Window")) {
                    onActivate(item.actionWindowID)
                }

                if item.canHide {
                    actionButton(label: String(localized: "Hide")) {
                        onHide(item.actionWindowID)
                    }
                }

                if item.canMinimize {
                    actionButton(label: String(localized: "Minimize")) {
                        onMinimize(item.actionWindowID)
                    }
                }

                if item.canClose {
                    actionButton(label: String(localized: "Close Window")) {
                        for windowID in item.memberWindowIDs { onClose(windowID) }
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .frame(width: 260, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .fill(Color.white.opacity(0.09))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onTapGesture {
            onToggle(item.actionWindowID)
        }
    }

    /// 단일 슬롯은 아이콘과 실행 피드백 테두리만 표시.
    private func compactTaskStripChip(
        _ item: StripItem,
        feedback: IntentFeedbackState.Entry?
    ) -> some View {
        let borderColor = feedback.map { feedbackColor($0).opacity(0.36) } ?? Color.white.opacity(0.08)

        return appIcon(for: item)
            .padding(12)
            .frame(width: 58, height: 58)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(Color.white.opacity(0.09))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(borderColor, lineWidth: 1)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .transition(.opacity.combined(with: .scale(scale: 0.92)))
            .onTapGesture {
                onToggle(item.actionWindowID)
            }
    }

    /// 대표 창에 동작을 전달하되 닫기는 슬롯의 모든 실제 창에 적용.
    @ViewBuilder
    private func taskStripContextMenu(_ item: StripItem) -> some View {
        Button("Activate Window") {
            onActivate(item.actionWindowID)
        }

        if item.canHide {
            Button("Hide") {
                onHide(item.actionWindowID)
            }
        }

        if item.canMinimize {
            Button("Minimize") {
                onMinimize(item.actionWindowID)
            }
        }

        if item.canClose {
            Divider()
            Button("Close Window") {
                for windowID in item.memberWindowIDs { onClose(windowID) }
            }
        }
    }

    private func appIcon(for item: StripItem) -> some View {
        ZStack(alignment: .bottomTrailing) {
            Image(
                nsImage: AppIconResolver.icon(
                    for: item.bundleIdentifier ?? item.appID,
                    points: 28,
                    displayScale: displayScale,
                    colorScheme: colorScheme,
                    allowsRendering: true
                )
            )
            .resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: 28, height: 28)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .shadow(color: .black.opacity(0.18), radius: 2, y: 1)

            Circle()
                .fill(statusColor(item.status))
                .frame(width: 9, height: 9)
                .overlay(
                    Circle()
                        .stroke(Color.black.opacity(0.46), lineWidth: 1)
                )
                .offset(x: 2, y: 2)
        }
        .frame(width: 32, height: 32)
        .accessibilityLabel(String(format: String(localized: "%@ app icon"), item.title))
    }

    private func statusColor(_ status: String) -> Color {
        switch status {
        case WindowStatus.minimized.rawValue:
            return Color(red: 0.95, green: 0.74, blue: 0.21)
        case WindowStatus.hidden.rawValue:
            return Color(red: 0.85, green: 0.48, blue: 0.24)
        case WindowStatus.disappeared.rawValue:
            return Color(red: 0.64, green: 0.66, blue: 0.70)
        case WindowStatus.active.rawValue:
            return Color(red: 0.35, green: 0.82, blue: 0.56)
        default:
            return Color(red: 0.43, green: 0.66, blue: 1.0)
        }
    }

    private func actionButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 10, weight: .bold, design: .rounded))
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.12), in: Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.82))
    }

    /// 요청 동작과 처리 단계를 조합해 디버그 화면의 피드백 문구 선택.
    private func feedbackText(_ feedback: IntentFeedbackState.Entry) -> String {
        switch feedback.phase {
        case .pending:
            switch feedback.action {
            case .toggle:
                return String(localized: "Switching window…")
            case .activate:
                return String(localized: "Bringing window to front…")
            case .minimize:
                return String(localized: "Minimizing window…")
            case .hide:
                return String(localized: "Hiding app…")
            case .close:
                return String(localized: "Closing window…")
            case .quit:
                return String(localized: "Quitting app…")
            case .newWindow:
                return String(localized: "Opening new window…")
            }
        case .success:
            switch feedback.action {
            case .toggle:
                return String(localized: "Window switched")
            case .activate:
                return String(localized: "Window brought to front")
            case .minimize:
                return String(localized: "Window minimized")
            case .hide:
                return String(localized: "App hidden")
            case .close:
                return String(localized: "Window closed")
            case .quit:
                return String(localized: "App quit")
            case .newWindow:
                return String(localized: "New window requested")
            }
        case .failure:
            switch feedback.action {
            case .toggle:
                return String(localized: "Couldn’t switch window")
            case .activate:
                return String(localized: "Couldn’t bring window to front")
            case .minimize:
                return String(localized: "Couldn’t minimize window")
            case .hide:
                return String(localized: "Couldn’t hide app")
            case .close:
                return String(localized: "Couldn’t close window")
            case .quit:
                return String(localized: "Couldn’t quit app")
            case .newWindow:
                return String(localized: "Couldn’t open new window")
            }
        }
    }

    /// 알려진 창 상태만 디버그 표시 문구로 바꾸고 나머지는 원문 유지.
    private func localizedStatus(_ status: String) -> String {
        switch status {
        case WindowStatus.active.rawValue:
            return String(localized: "Active")
        case WindowStatus.inactive.rawValue:
            return String(localized: "Inactive")
        case WindowStatus.minimized.rawValue:
            return String(localized: "Minimized")
        case WindowStatus.hidden.rawValue:
            return String(localized: "Hidden")
        case WindowStatus.closedPending.rawValue:
            return String(localized: "Waiting for window to close")
        case WindowStatus.disappeared.rawValue:
            return String(localized: "Temporarily missing")
        default:
            return status
        }
    }

    private func feedbackColor(_ feedback: IntentFeedbackState.Entry) -> Color {
        switch feedback.phase {
        case .pending:
            return Color(red: 0.95, green: 0.74, blue: 0.21)
        case .success:
            return Color(red: 0.35, green: 0.82, blue: 0.56)
        case .failure:
            return Color(red: 0.95, green: 0.43, blue: 0.40)
        }
    }
}

struct DebugConsoleView: View {
    @EnvironmentObject var runtime: AppRuntime
    @EnvironmentObject var debugState: DebugRuntimeState

    var body: some View {
        ContentView(
            snapshot: runtime.snapshot,
            hasRequiredPermissions: runtime.hasRequiredPermissions,
            observationStatusText: debugState.observationStatusText,
            feedbackEntriesByWindowID: debugState.feedbackEntriesByWindowID,
            onToggle: runtime.toggle(windowID:),
            onActivate: runtime.activate(windowID:),
            onMinimize: runtime.minimize(windowID:),
            onHide: runtime.hide(windowID:),
            onClose: runtime.close(windowID:)
        )
    }
}
