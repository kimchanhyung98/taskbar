import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
struct StartMenuView: View {
    @ObservedObject var catalog: StartMenuCatalog
    @ObservedObject var recent: RecentAppStore
    @ObservedObject var pins: DrawerStore
    @ObservedObject var taskbarPins: KeptAppStore
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var search: StartMenuSearch
    let onOpen: (StartMenuApp) -> Void
    let onClose: () -> Void

    @State private var selection: StartMenuSelection?
    @State private var hoveredID: String?
    @State private var pinDrag: (source: String, token: UUID)?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let scale: CGFloat = 1
    private let fontSize: CGFloat = 13
    private var searching: Bool { !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        let pinned = catalog.pinnedApplications(pins.bundleIDs)
        let history = settings.showRecentApps ? recent.visibleApps(resolving: catalog.application(bundleID:)) : []
        let results = catalog.matching(search.query, including: pinned.compactMap(\.application) + history)
        GeometryReader { bounds in
            let listWidth = floor(bounds.size.width * 0.4)
            let columns = pinnedColumns(pinned, width: max(0, bounds.size.width - listWidth - 8))
            let sections = navigationSections(pinned, history: history, results: results, columns: columns)
            VStack(spacing: 0) {
                StartMenuSearchField(
                    text: $search.query,
                    fontSize: fontSize,
                    move: { command in
                        if command == .left || command == .right {
                            guard !searching, selection != nil else { return false }
                        }
                        selection = StartMenuInteraction.move(
                            command,
                            current: selection,
                            sections: sections,
                            searching: searching
                        )
                        return true
                    },
                    submit: {
                        let app: StartMenuApp?
                        if selection?.section == .pinned {
                            app = pinned.first(where: { $0.id == selection?.bundleID })?.application
                        } else if selection?.section == .recent {
                            app = history.first(where: { $0.bundleID == selection?.bundleID })
                        } else if selection?.section == .all {
                            app = results.first(where: { $0.bundleID == selection?.bundleID })
                        } else {
                            app = searching ? results.first : nil
                        }
                        if let app { onOpen(app) }
                    },
                    focusSearch: { selection = nil },
                    cancel: { marked in search.cancel(hasMarkedText: marked, dismiss: onClose) }
                )
                .frame(height: 30)
                .padding(EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 14))
                if searching {
                    appList(results).id(search.query)
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        appList(results).frame(width: listWidth)
                        Rectangle().fill(Color.primary.opacity(0.12))
                            .frame(width: 1).frame(width: 8)
                        rightSections(pinned, history: history, columns: columns)
                    }
                }
            }
            .onChange(of: search.query) { _ in
                selection =
                    searching ? results.first.map { StartMenuSelection(section: .all, bundleID: $0.bundleID) } : nil
            }
            .onChange(of: sections) { values in
                selection = StartMenuInteraction.reconciledSelection(selection, sections: values)
            }
        }
        .background {
            if !reduceTransparency {
                Rectangle().fill(.regularMaterial)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func navigationSections(
        _ pinned: [StartMenuPin],
        history: [StartMenuApp],
        results: [StartMenuApp],
        columns: Int
    ) -> [StartMenuNavigationSection] {
        let all = StartMenuNavigationSection(section: .all, ids: results.map(\.bundleID))
        guard !searching else { return [all] }
        return [
            all,
            StartMenuNavigationSection(
                section: .pinned,
                ids: pinned.map { $0.application?.bundleID },
                columns: columns
            ),
            StartMenuNavigationSection(section: .recent, ids: history.map(\.bundleID)),
        ]
    }

    private func appList(_ results: [StartMenuApp]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    sectionHeading(String(localized: "All apps"))
                    if results.isEmpty { emptyRow(String(localized: "No matching apps")) }
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(results.enumerated()), id: \.element.bundleID) { index, app in
                            if index == 0 || results[index - 1].heading != app.heading {
                                sectionHeading(app.heading)
                            }
                            row(app, section: .all)
                        }
                    }
                }.padding(.bottom, 8)
            }
            .onChange(of: selection) { value in
                if let value, value.section == .all { proxy.scrollTo(value.scrollID) }
            }
        }
    }

    private func rightSections(_ pinned: [StartMenuPin], history: [StartMenuApp], columns: Int) -> some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView { VStack(alignment: .leading) { pinnedSection(pinned, columns: columns) } }
                        .onChange(of: selection) {
                            if let value = $0, value.section == .pinned { proxy.scrollTo(value.scrollID) }
                        }
                }.frame(
                    height: settings.showRecentApps
                        ? max(60, (geometry.size.height - 8) * 0.65) : geometry.size.height
                )
                if settings.showRecentApps {
                    Rectangle().fill(Color.primary.opacity(0.12))
                        .frame(height: 1).frame(height: 8)
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                sectionHeading(String(localized: "Recent apps"))
                                if history.isEmpty {
                                    emptyRow(String(localized: "No recent apps"))
                                } else {
                                    ForEach(history) { app in row(app, section: .recent) }
                                }
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }.onChange(of: selection) {
                            if let value = $0, value.section == .recent { proxy.scrollTo(value.scrollID) }
                        }
                    }
                }
            }
        }
    }

    private func pinnedColumns(_ pinned: [StartMenuPin], width: CGFloat) -> Int {
        let spacing: CGFloat = 2
        var minimumWidth = 36 * scale
        if pinned.contains(where: { $0.application == nil }) {
            let text = String(localized: "Not installed")
            let font = NSFont.systemFont(ofSize: max(10, fontSize - 2))
            for word in text.split(whereSeparator: { $0.isWhitespace }) {
                minimumWidth = max(
                    minimumWidth,
                    ceil((String(word) as NSString).size(withAttributes: [.font: font]).width) + 4
                )
            }
        }
        return max(
            1,
            min(5, Int((max(0, width - 20) + spacing) / (minimumWidth + spacing)))
        )
    }

    private func pinnedSection(_ pinned: [StartMenuPin], columns: Int) -> some View {
        let spacing: CGFloat = 2
        return Group {
            sectionHeading(String(localized: "Pinned apps"))
            if pinned.isEmpty {
                emptyRow(String(localized: "Right-click an app to pin it here."))
            } else {
                LazyVGrid(
                    columns: Array(
                        repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top),
                        count: columns
                    ),
                    spacing: spacing
                ) {
                    ForEach(pinned) { pin in
                        pinnedCell(pin)
                    }
                }
                .padding(.horizontal, 10)
            }
        }
    }

    private func pinnedCell(_ pin: StartMenuPin) -> some View {
        let key = "pin-" + pin.id
        let name = pin.application?.name ?? AppDisplayNameResolver.displayName(for: pin.id)
        let labelSize = max(10, fontSize - 2)
        let label = VStack(spacing: 4) {
            if let app = pin.application {
                StartMenuAppIcon(app: app, size: 32 * scale)
            } else {
                Image(systemName: "app")
                    .font(.system(size: 26 * scale))
                    .foregroundColor(.secondary)
                    .frame(width: 32 * scale, height: 32 * scale)
                    .accessibilityHidden(true)
            }
            GeometryReader { geometry in
                let text = Text(verbatim: name)
                    .font(.system(size: labelSize))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
                if (name as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: labelSize)]).width
                    > geometry.size.width
                {
                    text.help(name)
                } else {
                    text
                }
            }
            .frame(height: ceil(labelSize * 1.4))
            if pin.application == nil {
                Text(String(localized: "Not installed"))
                    .font(.system(size: labelSize))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
        }
        .padding(.horizontal, 2)
        .padding(.vertical, 6 * scale)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .contentShape(Rectangle())
        return Group {
            if let app = pin.application {
                Button {
                    onOpen(app)
                } label: {
                    label
                }
                .buttonStyle(.plain)
            } else {
                label.accessibilityElement(children: .combine)
            }
        }
        .background(highlight((hoveredID == key) || selection?.scrollID == key))
        .id(key)
        .onHover { hover(key, inside: $0) }
        .contextMenu {
            if let app = pin.application {
                menu(for: app, recentItem: false)
            } else {
                unpinButton(pin.id)
            }
        }
        .onDrag {
            let token = UUID()
            pinDrag = (pin.id, token)
            let provider = NSItemProvider()
            provider.registerDataRepresentation(forTypeIdentifier: Self.pinType.identifier, visibility: .ownProcess) {
                completion in
                completion(Data(token.uuidString.utf8), nil)
                return nil
            }
            return provider
        }
        .onDrop(of: [Self.pinType], isTargeted: nil) { providers in
            guard let provider = providers.first, let drag = pinDrag else { return false }
            provider.loadDataRepresentation(forTypeIdentifier: Self.pinType.identifier) { data, _ in
                guard data == Data(drag.token.uuidString.utf8) else { return }
                DispatchQueue.main.async {
                    // 이전 드래그의 비동기 데이터가 새 순서를 덮어쓰지 않도록 토큰 비교.
                    guard pinDrag?.token == drag.token else { return }
                    pinDrag = nil
                    pins.move(drag.source, to: pin.id)
                }
            }
            return true
        }
    }

    private func row(_ app: StartMenuApp, section: StartMenuSection) -> some View {
        let key = StartMenuSelection(section: section, bundleID: app.bundleID).scrollID
        return Button {
            onOpen(app)
        } label: {
            HStack(spacing: 10) {
                StartMenuAppIcon(app: app, size: 22 * scale)
                Text(verbatim: app.name)
                    .font(.system(size: fontSize))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: max(fontSize + 6, 32 * scale))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(highlight((hoveredID == key) || selection?.scrollID == key))
        .id(key)
        .onHover { hover(key, inside: $0) }
        .contextMenu { menu(for: app, recentItem: section == .recent) }
        .padding(.horizontal, 6)
    }

    private static let pinType = UTType(exportedAs: "io.github.kimchanhyung98.taskbar.start-menu-pin")

    @ViewBuilder
    private func menu(for app: StartMenuApp, recentItem: Bool) -> some View {
        let id = app.bundleID
        if pins.contains(id) {
            unpinButton(id)
        } else {
            Button(String(localized: "Pin to Start menu")) {
                pins.add(id)
            }
        }
        Button(taskbarPins.contains(id) ? String(localized: "Unpin from Taskbar") : String(localized: "Pin to Taskbar"))
        {
            if taskbarPins.contains(id) {
                taskbarPins.remove(id)
            } else {
                taskbarPins.add(id)
            }
        }
        if recentItem {
            Divider()
            Button(String(localized: "Remove from recents")) { recent.remove(id) }
        }
    }

    private func unpinButton(_ id: String) -> some View {
        Button(String(localized: "Unpin from Start menu")) {
            pins.remove(id)
        }
    }

    private func sectionHeading(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: max(10, fontSize - 1), weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 4)
    }

    private func emptyRow(_ title: String) -> some View {
        Text(verbatim: title)
            .font(.system(size: fontSize))
            .foregroundColor(.secondary)
            .padding(.horizontal, 18)
            .padding(.vertical, 4)
    }

    private func highlight(_ active: Bool) -> some View {
        RoundedRectangle(cornerRadius: 5).fill(active ? Color.primary.opacity(0.11) : .clear)
    }

    private func hover(_ key: String, inside: Bool) {
        if inside { hoveredID = key } else if hoveredID == key { hoveredID = nil }
    }

}

@MainActor
private struct StartMenuAppIcon: View {
    let app: StartMenuApp
    let size: CGFloat
    @ObservedObject private var revision = AppIconRevision.shared
    @Environment(\.displayScale) private var displayScale
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Image(
            nsImage: AppIconResolver.icon(
                for: app.bundleID,
                at: app.url,
                points: size,
                displayScale: displayScale,
                colorScheme: colorScheme,
                allowsRendering: true
            )
        )
        .resizable()
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}
