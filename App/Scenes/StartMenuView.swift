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
    let frequentAppIDs: [String]
    let onOpen: (StartMenuApp) -> Void
    let onClose: () -> Void

    @StateObject var files = StartMenuFileStore()
    @State private var showsAllCatalog = false
    @State private var listDragOrigin: Double?
    @State private var pinsDragOrigin: Double?
    @State private var fileOpenFailed = false
    @State private var selection: StartMenuSelection?
    @State private var hoveredID: String?
    @State private var pinDrag: (source: String, token: UUID)?
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var scale: CGFloat { CGFloat(settings.startMenuScale) / 100 }
    private var fontSize: CGFloat { CGFloat(settings.startMenuFontSize) }
    private var usesTiles: Bool { settings.theme == .windows10 }
    private var searching: Bool { !search.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    private var preferences: StartMenuPreferences { settings.startMenuPreferences }
    private var fileSource: StartMenuRecentSource {
        settings.theme == .windows11 && settings.showRecentApps ? preferences.recentSource : .apps
    }
    private var historySection: StartMenuSection { usesTiles ? .frequent : .recent }
    private var recentCandidates: [StartMenuApp] {
        recent.visibleApps(resolving: catalog.application(bundleID:))
    }
    private var recentLayout: StartMenuRecentLayout {
        StartMenuRecentLayout(
            source: fileSource,
            limit: settings.recentAppLimit,
            availableApps: recentCandidates.count,
            fileCount: files.files.count,
            isLoading: files.isLoading
        )
    }

    private var historyApps: [StartMenuApp] {
        if usesTiles {
            guard settings.showFrequentApps else { return [] }
            return Array(frequentAppIDs.lazy.compactMap(catalog.application(bundleID:)).prefix(3))
        }
        guard settings.showRecentApps else { return [] }
        return settings.theme == .windows11
            ? Array(recentCandidates.prefix(recentLayout.appCount)) : recentCandidates
    }

    private var fileLimit: Int {
        recentLayout.fileLimit
    }

    var body: some View {
        let pinned = preferences.showsPins ? catalog.pinnedApplications(pins.bundleIDs) : []
        let visibleHistory = historyApps
        let recentSearchApps: [StartMenuApp] =
            usesTiles && searching && settings.showRecentApps
            ? recent.visibleApps(resolving: catalog.application(bundleID:)) : []
        let matches = catalog.matching(
            search.query,
            including: pinned.compactMap(\.application) + visibleHistory + recentSearchApps
        )
        let results = orderedResults(matches)
        GeometryReader { bounds in
            let hasListPane = preferences.showsAllApps || (usesTiles && !visibleHistory.isEmpty)
            let listWidth = floor(bounds.size.width * preferences.listFraction)
            let pinnedWidth =
                settings.theme != .windows11 && hasListPane
                ? max(0, bounds.size.width - listWidth - 8) : bounds.size.width
            let columns = pinnedColumns(pinned, width: pinnedWidth)
            let sections = navigationSections(pinned, history: visibleHistory, results: results, columns: columns)
            VStack(spacing: 0) {
                StartMenuSearchField(
                    text: $search.query,
                    fontSize: fontSize,
                    move: { command in
                        if command == .left || command == .right {
                            // 검색 중에는 좌우 방향키를 입력 커서 이동에 사용.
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
                        switch selection?.section {
                        case .catalogNavigation:
                            toggleCatalog()
                            return
                        case .pinned:
                            app = pinned.first(where: { $0.id == selection?.bundleID })?.application
                        case .frequent, .recent:
                            app = visibleHistory.first(where: { $0.bundleID == selection?.bundleID })
                        case .all:
                            app = results.first(where: { $0.bundleID == selection?.bundleID })
                        case nil:
                            app = searching ? results.first : nil
                        }
                        if let app {
                            onOpen(app)
                        } else if let file = files.files.first(where: { $0.id == selection?.bundleID }) {
                            openFile(file)
                        }
                    },
                    focusSearch: { selection = nil },
                    cancel: { marked in search.cancel(hasMarkedText: marked, dismiss: onClose) }
                )
                .frame(height: max(26, 30 * scale))
                .padding(EdgeInsets(top: 12, leading: 14, bottom: 10, trailing: 14))
                if searching {
                    appList(results, historyApps: [], columns: columns).id(search.query)
                } else if settings.theme == .windows11 {
                    if showsAllCatalog && preferences.showsAllApps {
                        HStack {
                            catalogNavigationButton
                            Spacer()
                        }.padding(.horizontal, 14)
                        appList(results, historyApps: [], columns: columns)
                    } else {
                        if preferences.showsAllApps {
                            HStack {
                                Spacer()
                                catalogNavigationButton
                            }.padding(.horizontal, 14)
                        }
                        rightSections(pinned, history: visibleHistory, columns: columns)
                    }
                } else {
                    HStack(alignment: .top, spacing: 0) {
                        if hasListPane {
                            appList(
                                results,
                                historyApps: usesTiles ? visibleHistory : [],
                                columns: columns
                            )
                            .frame(
                                width: preferences.showsPins || (!usesTiles && settings.showRecentApps)
                                    ? listWidth : bounds.size.width
                            )
                        }
                        if preferences.showsPins || (!usesTiles && settings.showRecentApps) {
                            if hasListPane { resizeDivider(vertical: true, extent: bounds.size.width) }
                            rightSections(pinned, history: usesTiles ? [] : visibleHistory, columns: columns)
                        }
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
            if settings.usesGlassBackground && !reduceTransparency {
                Rectangle().fill(.regularMaterial)
            } else {
                Color(nsColor: .windowBackgroundColor)
            }
        }
        .onAppear { files.load(source: fileSource, limit: fileLimit) }
        .onChange(of: fileSource) { files.load(source: $0, limit: fileLimit) }
        .onChange(of: fileLimit) { files.load(source: fileSource, limit: $0) }
        .onDisappear { files.stop() }
        .alert(String(localized: "Couldn’t Open File"), isPresented: $fileOpenFailed) {
            Button("OK") {}
        } message: {
            Text("The file may have moved or is no longer available.")
        }
        .clipShape(RoundedRectangle(cornerRadius: usesTiles ? 0 : 12 * scale, style: .continuous))
    }

    private func navigationSections(
        _ pinned: [StartMenuPin],
        history: [StartMenuApp],
        results: [StartMenuApp],
        columns: Int
    ) -> [StartMenuNavigationSection] {
        let all = StartMenuNavigationSection(
            section: .all,
            ids: results.map(\.bundleID),
            columns: settings.theme == .windows11 && preferences.catalogView == .grid && !searching ? columns : 1
        )
        guard !searching else { return [all] }
        let catalogNavigation = StartMenuNavigationSection(section: .catalogNavigation, ids: ["catalog"])
        if settings.theme == .windows11 && showsAllCatalog && preferences.showsAllApps {
            return [catalogNavigation, all]
        }
        let pinnedSection = StartMenuNavigationSection(
            section: .pinned,
            ids: preferences.showsPins ? pinned.map { $0.application?.bundleID } : [],
            columns: columns
        )
        let historySection = StartMenuNavigationSection(
            section: historySection,
            ids: history.map(\.bundleID) + files.files.map(\.id)
        )
        if settings.theme == .windows11 {
            return [pinnedSection, historySection] + (preferences.showsAllApps ? [catalogNavigation] : [])
        }
        let listSection = StartMenuNavigationSection(
            section: .all,
            ids: preferences.showsAllApps ? results.map(\.bundleID) : []
        )
        return usesTiles ? [historySection, listSection, pinnedSection] : [listSection, pinnedSection, historySection]
    }

    /// 검색 필드의 키보드 탐색과 마우스 클릭이 같은 페이지 전환 사용.
    private var catalogNavigationButton: some View {
        Button(showsAllCatalog ? String(localized: "Back") : String(localized: "All apps"), action: toggleCatalog)
            .padding(4)
            .background(highlight(selection?.section == .catalogNavigation))
            .accessibilityAddTraits(selection?.section == .catalogNavigation ? .isSelected : [])
    }

    private func toggleCatalog() {
        showsAllCatalog.toggle()
        selection = nil
    }

    /// 이름별 구역과 최근·고정 앱을 배치하고 키보드 선택 항목으로 스크롤.
    private func appList(
        _ results: [StartMenuApp],
        historyApps: [StartMenuApp],
        columns: Int
    ) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    if !searching && !historyApps.isEmpty {
                        historyList(historyApps)
                        if preferences.showsAllApps { Divider().padding(.vertical, 4) }
                    }
                    if searching || preferences.showsAllApps {
                        sectionHeading(String(localized: "All apps"))
                        if results.isEmpty {
                            emptyRow(String(localized: "No matching apps"))
                        }
                        if settings.theme == .windows11 && !searching && preferences.catalogView == .grid {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: columns), spacing: 8) {
                                ForEach(results) { app in
                                    Button {
                                        onOpen(app)
                                    } label: {
                                        VStack(spacing: 5) {
                                            StartMenuAppIcon(app: app, size: 30 * scale)
                                            Text(app.name).font(.system(size: max(10, fontSize - 1))).lineLimit(1)
                                        }.frame(maxWidth: .infinity).padding(8)
                                    }.buttonStyle(.plain)
                                        .background(
                                            highlight(
                                                selection == StartMenuSelection(section: .all, bundleID: app.bundleID)
                                            )
                                        )
                                        .id(StartMenuSelection(section: .all, bundleID: app.bundleID).scrollID)
                                        .contextMenu { menu(for: app, recentItem: false) }
                                }
                            }.padding(.horizontal, 10)
                        } else {
                            LazyVStack(alignment: .leading, spacing: 2) {
                                ForEach(Array(results.enumerated()), id: \.element.bundleID) { index, app in
                                    let heading = catalogHeading(app)
                                    if index == 0 || catalogHeading(results[index - 1]) != heading {
                                        sectionHeading(heading)
                                    }
                                    row(app, section: .all)
                                }
                            }
                        }
                    }
                }
                .padding(.bottom, 8)
            }
            .onChange(of: selection) { value in
                if let value, value.section != .pinned { proxy.scrollTo(value.scrollID) }
            }
        }
    }

    /// 고정·최근 영역은 각각 스크롤하고 한 영역을 숨기면 남은 영역이 전체 공간 사용.
    private func rightSections(_ pinned: [StartMenuPin], history: [StartMenuApp], columns: Int) -> some View {
        GeometryReader { geometry in
            let hasHistory =
                !usesTiles && settings.showRecentApps
                && (settings.theme != .windows11 || !history.isEmpty || !files.files.isEmpty || files.isLoading)
            VStack(spacing: 0) {
                if preferences.showsPins {
                    ScrollViewReader { proxy in
                        ScrollView { VStack(alignment: .leading) { pinnedSection(pinned, columns: columns) } }
                            .onChange(of: selection) {
                                if let value = $0, value.section == .pinned { proxy.scrollTo(value.scrollID) }
                            }
                    }.frame(
                        height: hasHistory
                            ? max(60, (geometry.size.height - 8) * preferences.pinsFraction) : geometry.size.height
                    )
                }
                if hasHistory {
                    if preferences.showsPins { resizeDivider(vertical: false, extent: geometry.size.height - 8) }
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 2) {
                                if settings.theme != .windows11 {
                                    historyList(history)
                                } else {
                                    sectionHeading(recentHeading(hasApps: !history.isEmpty))
                                    ForEach(history) { app in row(app, section: .recent) }
                                    if files.isLoading {
                                        ProgressView().controlSize(.small).padding(14)
                                    }
                                    ForEach(files.files) { file in
                                        Button {
                                            openFile(file)
                                        } label: {
                                            HStack(spacing: 8) {
                                                Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                                                    .resizable().frame(width: 22, height: 22)
                                                Text(file.name).lineLimit(1)
                                                Spacer()
                                            }.padding(.horizontal, 14).padding(.vertical, 5).contentShape(Rectangle())
                                        }.buttonStyle(.plain).help(file.name)
                                            .background(highlight(selection?.bundleID == file.id))
                                            .id(StartMenuSelection(section: .recent, bundleID: file.id).scrollID)
                                    }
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

    /// 대체 표시가 끝나면 실제 내용에 맞는 제목 사용.
    private func recentHeading(hasApps: Bool) -> String {
        if hasApps {
            return files.files.isEmpty && !files.isLoading
                ? String(localized: "Recent apps") : String(localized: "Recent Items")
        }
        return files.state.source == .downloads ? String(localized: "Downloads") : String(localized: "Recent Files")
    }

    private func resizeDivider(vertical: Bool, extent: CGFloat) -> some View {
        Rectangle().fill(Color.primary.opacity(0.12))
            .frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
            .frame(width: vertical ? 8 : nil, height: vertical ? nil : 8)
            .contentShape(Rectangle())
            .help(
                preferences.locked ? String(localized: "Section sizes are locked") : String(localized: "Drag to resize")
            )
            .gesture(
                DragGesture(minimumDistance: 1).onChanged { value in
                    guard !preferences.locked, extent > 0 else { return }
                    var next = preferences
                    if vertical {
                        if listDragOrigin == nil { listDragOrigin = preferences.listFraction }
                        next.listFraction = (listDragOrigin ?? 0.4) + value.translation.width / extent
                    } else {
                        if pinsDragOrigin == nil { pinsDragOrigin = preferences.pinsFraction }
                        next.pinsFraction = (pinsDragOrigin ?? 0.65) + value.translation.height / extent
                    }
                    settings.setStartMenuPreferences(next)
                }.onEnded { _ in
                    listDragOrigin = nil
                    pinsDragOrigin = nil
                }
            )
    }

    private func openFile(_ file: StartMenuFile) {
        if NSWorkspace.shared.open(file.url) { onClose() } else { fileOpenFailed = true }
    }

    private func orderedResults(_ apps: [StartMenuApp]) -> [StartMenuApp] {
        guard settings.theme == .windows11, preferences.catalogView == .categories, !searching else { return apps }
        return apps.sorted {
            let lhs = catalogHeading($0)
            let rhs = catalogHeading($1)
            return lhs == rhs
                ? StartMenuApp.orderedByName($0, $1) : lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }
    private func catalogHeading(_ app: StartMenuApp) -> String {
        guard settings.theme == .windows11, preferences.catalogView == .categories, !searching else {
            return app.heading
        }
        return app.categoryDisplayName
    }

    /// 설정한 열 수를 공간에 맞춰 줄이고 미설치 안내의 단어가 잘리지 않도록 최소 너비 확보.
    private func pinnedColumns(_ pinned: [StartMenuPin], width: CGFloat) -> Int {
        let spacing: CGFloat = usesTiles ? 4 : 2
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
            min(settings.startMenuColumns, Int((max(0, width - 20) + spacing) / (minimumWidth + spacing)))
        )
    }

    private func pinnedSection(_ pinned: [StartMenuPin], columns: Int) -> some View {
        let spacing: CGFloat = usesTiles ? 4 : 2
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

    /// 설치된 앱은 실행 버튼으로, 없는 앱은 해제 가능한 자리표시자로 표시.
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
                    .foregroundColor(usesTiles && hoveredID == key ? .accentColor : nil)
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
        .frame(minHeight: usesTiles ? 68 * scale : nil)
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
        .background(highlight((!usesTiles && hoveredID == key) || selection?.scrollID == key))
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

    private static let pinType = UTType(exportedAs: "io.github.kimchanhyung98.taskbar.start-menu-pin")

    /// Windows 10은 사용 빈도 순위, 다른 테마는 최근 목록과 빈 상태 안내 표시.
    private func historyList(_ apps: [StartMenuApp]) -> some View {
        Group {
            sectionHeading(usesTiles ? String(localized: "Frequently used apps") : String(localized: "Recent apps"))
            if apps.isEmpty {
                emptyRow(String(localized: "No recent apps"))
            } else {
                ForEach(apps) { app in row(app, section: historySection) }
            }
        }
    }

    /// 같은 앱이 최근·전체 목록에 함께 있어도 호버와 키보드 선택은 영역별로 구분.
    private func row(_ app: StartMenuApp, section: StartMenuSection) -> some View {
        let key = StartMenuSelection(section: section, bundleID: app.bundleID).scrollID
        return Button {
            onOpen(app)
        } label: {
            HStack(spacing: 10) {
                StartMenuAppIcon(app: app, size: 22 * scale)
                Text(verbatim: app.name)
                    .font(.system(size: fontSize))
                    .foregroundColor(usesTiles && hoveredID == key ? .accentColor : nil)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .frame(height: max(fontSize + 6, 32 * scale))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(highlight((!usesTiles && hoveredID == key) || selection?.scrollID == key))
        .id(key)
        .onHover { hover(key, inside: $0) }
        .contextMenu { menu(for: app, recentItem: section == .recent) }
        .padding(.horizontal, 6)
    }

    /// 시작 메뉴·작업 표시줄 고정을 독립적으로 처리하고 최근 항목에만 기록 제거 제공.
    @ViewBuilder
    private func menu(for app: StartMenuApp, recentItem: Bool) -> some View {
        let id = app.bundleID
        if pins.contains(id) {
            unpinButton(id)
        } else {
            Button(String(localized: "Pin to Start menu")) {
                pins.add(id)
            }
            .disabled(!pins.canAdd(id))
        }
        Button(taskbarPins.contains(id) ? String(localized: "Unpin from Taskbar") : String(localized: "Pin to Taskbar"))
        {
            if taskbarPins.contains(id) {
                taskbarPins.remove(id)
            } else {
                taskbarPins.add(id)
            }
        }
        .disabled(!taskbarPins.canKeep(id))
        if recentItem {
            Divider()
            Button(String(localized: "Remove from recents")) { recent.remove(id) }
        }
    }

    /// 설치되지 않은 앱도 해당 위치에서 고정 해제.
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
        RoundedRectangle(cornerRadius: usesTiles ? 0 : 5).fill(active ? Color.primary.opacity(0.11) : .clear)
    }

    /// 이전 행의 지연된 이탈 이벤트가 현재 호버 행을 지우지 않도록 식별자 확인.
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
