import AppKit
import Combine
import SwiftUI
import Vision
import XCTest

@MainActor
final class StartMenuInteractionTests: XCTestCase {
    func testRecentHeadingAppearsOnlyInTheRecentPane() throws {
        for theme in [TaskbarTheme.recommended, .windows11] {
            let (window, host) = makeMenuHost(theme: theme, recentIDs: ["com.apple.finder"])
            defer { window.close() }
            let text = try renderedText(host)
            XCTAssertEqual(text.filter { $0 == "pinned apps" }.count, 1, "\(theme): \(text)")
            XCTAssertEqual(text.filter { $0 == "recent apps" }.count, 1, "\(theme): \(text)")
        }
    }

    func testHistoryDividerOnlyAppearsBetweenFrequentAndAllApps() throws {
        let finder = ["com.apple.finder"]
        for theme in TaskbarTheme.allCases {
            let (window, host) = makeMenuHost(theme: theme, recentIDs: finder, frequentIDs: finder)
            defer { window.close() }
            let settings = host.rootView.settings
            settings.setUsesGlassBackground(false)
            var preferences = settings.startMenuPreferences
            preferences.showsPins = false  // 고정 영역과 최근 항목 사이의 크기 조절선 제외.
            for showsAllApps in [true, false] {
                preferences.showsAllApps = showsAllApps
                settings.setStartMenuPreferences(preferences)
                let bitmap = try renderedBitmap(host)
                // 검색창과 모서리를 제외한 오른쪽 여백에는 목록 구분선만 가로로 지나간다.
                let x = bitmap.pixelsWide - Int(3 * window.backingScaleFactor)
                let rows = (bitmap.pixelsHigh / 8)..<(bitmap.pixelsHigh * 7 / 8)
                let background = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2))
                let hasDivider = rows.contains { bitmap.colorAt(x: x, y: $0) != background }
                XCTAssertEqual(hasDivider, theme == .windows10 && showsAllApps, "\(theme), all apps: \(showsAllApps)")
            }
        }
    }

    func testFileFallbackUsesDownloadsHeadingInActualMenu() throws {
        let query = StartMenuFileQueryStub()
        let files = StartMenuFileStore(metadata: query)
        let (window, host) = makeMenuHost(theme: .windows11, source: .files, fileStore: files)
        defer { window.close() }
        _ = try renderedText(host)
        query.complete(0, files: [])
        query.complete(1, files: [StartMenuFile(url: URL(fileURLWithPath: "/test/Report.txt"), date: Date())])
        let text = try renderedText(host)
        XCTAssertTrue(text.contains("downloads"), "\(text)")
        XCTAssertTrue(text.contains("report.txt"), "\(text)")
        XCTAssertFalse(text.contains("recent files"), "\(text)")
    }

    func testFileFallbackRecentAppCanBeSelectedWithKeyboard() async throws {
        let query = StartMenuFileQueryStub()
        query.canStart = false
        let files = StartMenuFileStore(metadata: query, readDownloads: { _, _ in [] })
        var opened: String?
        let (window, host) = makeMenuHost(
            theme: .windows11,
            source: .files,
            fileStore: files,
            recentIDs: ["com.apple.finder"],
            onOpen: { opened = $0.bundleID }
        )
        defer { window.close() }
        await waitForDownloadsFallback(files)
        let text = try renderedText(host)
        XCTAssertTrue(text.contains("recent apps"), "\(text)")
        XCTAssertTrue(text.contains { $0.split(whereSeparator: \.isWhitespace).contains("finder") }, "\(text)")
        func field(in view: NSView) -> StartMenuSearchField.Field? {
            if let field = view as? StartMenuSearchField.Field { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let search = try XCTUnwrap(field(in: host))
        let delegate = try XCTUnwrap(search.delegate as? StartMenuSearchField.Coordinator)
        let editor = NSTextView()
        XCTAssertTrue(delegate.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        _ = try renderedText(host)
        XCTAssertTrue(delegate.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertEqual(opened, "com.apple.finder")
    }

    func testEmptyFileAndAppHistoryCollapsesTheRecentPane() async throws {
        let query = StartMenuFileQueryStub()
        query.canStart = false
        let files = StartMenuFileStore(metadata: query, readDownloads: { _, _ in [] })
        let (window, host) = makeMenuHost(theme: .windows11, source: .files, fileStore: files)
        defer { window.close() }
        await waitForDownloadsFallback(files)
        let text = try renderedText(host)
        XCTAssertFalse(files.isLoading)
        XCTAssertTrue(text.contains("pinned apps"), "\(text)")
        XCTAssertFalse(text.contains(where: { $0.contains("recent") || $0 == "downloads" }), "\(text)")
    }

    func testKeyboardCanOpenAndLeaveWindows11Catalog() throws {
        let (window, host) = makeMenuHost(theme: .windows11)
        defer { window.close() }
        _ = try renderedText(host)
        func field(in view: NSView) -> StartMenuSearchField.Field? {
            if let field = view as? StartMenuSearchField.Field { return field }
            return view.subviews.lazy.compactMap { field(in: $0) }.first
        }
        let search = try XCTUnwrap(field(in: host))
        let delegate = try XCTUnwrap(search.delegate as? StartMenuSearchField.Coordinator)
        let editor = NSTextView()
        for shouldShowCatalog in [true, false] {
            XCTAssertTrue(delegate.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            XCTAssertTrue(
                delegate.control(search, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:)))
            )
            let text = try renderedText(host)
            XCTAssertEqual(text.contains("back"), shouldShowCatalog, "\(text)")
            XCTAssertFalse(text.contains("recent apps"), "기록이 없으면 최근 영역은 접힌 상태 유지: \(text)")
        }
    }

    private func waitForDownloadsFallback(_ files: StartMenuFileStore) async {
        let completed = expectation(description: "다운로드 대체 조회 완료")
        let observer = files.$state.first { $0.source == .downloads && !$0.isLoading }.sink { _ in
            completed.fulfill()
        }
        defer { observer.cancel() }
        await fulfillment(of: [completed], timeout: 2)
    }

    private func renderedBitmap(_ host: NSView) throws -> NSBitmapImageRep {
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        host.layoutSubtreeIfNeeded()
        let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        return bitmap
    }

    private func renderedText(_ host: NSView) throws -> [String] {
        let bitmap = try renderedBitmap(host)
        let request = VNRecognizeTextRequest()
        request.recognitionLanguages = ["en-US"]
        request.recognitionLevel = .accurate
        try VNImageRequestHandler(cgImage: XCTUnwrap(bitmap.cgImage)).perform([request])
        // Vision이 제목 옆의 세로획을 별도 문자로 읽을 수 있어 줄 양끝의 세로획과 공백만 제거.
        let lineEdges = CharacterSet(charactersIn: " |")
        return request.results?.compactMap {
            $0.topCandidates(1).first?.string.trimmingCharacters(in: lineEdges).lowercased()
        } ?? []
    }

    private func makeMenuHost(
        theme: TaskbarTheme,
        source: StartMenuRecentSource = .apps,
        fileStore: StartMenuFileStore? = nil,
        recentIDs: [String] = [],
        frequentIDs: [String] = [],
        onOpen: @escaping (StartMenuApp) -> Void = { _ in }
    ) -> (NSWindow, NSHostingView<StartMenuView>) {
        let suite = "StartMenuRenderingTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        let settings = AppSettingsStore(defaults: defaults)
        settings.applyThemeDefaults(theme)
        var preferences = settings.startMenuPreferences
        preferences.recentSource = source
        settings.setStartMenuPreferences(preferences)
        let recent = RecentAppStore(defaults: defaults)
        for id in recentIDs.reversed() { recent.record(id) }
        let host = NSHostingView(
            rootView: StartMenuView(
                catalog: StartMenuCatalog(directories: []),
                recent: recent,
                pins: DrawerStore(defaults: defaults) { nil },
                taskbarPins: KeptAppStore(defaults: defaults),
                settings: settings,
                search: StartMenuSearch(),
                frequentAppIDs: frequentIDs,
                onOpen: onOpen,
                onClose: {},
                files: fileStore ?? StartMenuFileStore()
            )
        )
        let window = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 650),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 650)
        window.orderBack(nil)
        return (window, host)
    }

    func testThemesPlaceMenuAtCenterOrLeftAboveBarOnSecondaryScreen() {
        let screen = CGRect(x: -1440, y: 80, width: 1440, height: 880)
        let bar = CGRect(x: -1440, y: 80, width: 1440, height: 30)
        XCTAssertEqual(
            StartMenuInteraction.frame(
                bar: bar,
                visibleScreen: screen,
                theme: .windows11,
                alignment: .center,
                scalePercent: 100
            ),
            CGRect(x: -1020, y: 110, width: 600, height: 650)
        )
        XCTAssertEqual(
            StartMenuInteraction.frame(
                bar: bar,
                visibleScreen: screen,
                theme: .windows10,
                alignment: .left,
                scalePercent: 100
            ),
            CGRect(x: -1440, y: 110, width: 640, height: 650)
        )
    }

    func testAlignmentChangesMenuOriginWithoutChangingThemeWidth() {
        let bar = CGRect(x: 0, y: 0, width: 1440, height: 40)
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        for theme in TaskbarTheme.allCases {
            let left = StartMenuInteraction.frame(
                bar: bar,
                visibleScreen: screen,
                theme: theme,
                alignment: .left,
                scalePercent: 100
            )
            let center = StartMenuInteraction.frame(
                bar: bar,
                visibleScreen: screen,
                theme: theme,
                alignment: .center,
                scalePercent: 100
            )
            XCTAssertEqual(left.minX, bar.minX)
            XCTAssertEqual(center.midX, bar.midX)
            XCTAssertEqual(left.size, center.size)
        }
    }

    func testCenteredMenuKeepsTaskbarAlignmentWithDockOnEitherSide() {
        let bar = CGRect(x: -1440, y: 80, width: 1440, height: 40)
        for visibleX in [bar.minX, bar.minX + 80] {
            let visible = CGRect(x: visibleX, y: bar.minY, width: 1360, height: 800)
            let frame = StartMenuInteraction.frame(
                bar: bar,
                visibleScreen: visible,
                theme: .windows11,
                alignment: .center,
                scalePercent: 100
            )
            XCTAssertEqual(frame.midX, bar.midX)
            XCTAssertTrue(visible.contains(frame))
        }

        let partial = CGRect(x: -800, y: bar.minY, width: 800, height: 800)
        let clamped = StartMenuInteraction.frame(
            bar: bar,
            visibleScreen: partial,
            theme: .windows11,
            alignment: .center,
            scalePercent: 100
        )
        XCTAssertEqual(clamped.minX, partial.minX)
        XCTAssertTrue(partial.contains(clamped))
    }

    func testScaledFrameFitsSmallScreenAndExcludesMenuBar() {
        let screen = CGRect(x: 225, y: -500, width: 535, height: 470)
        let bar = CGRect(x: 200, y: -500, width: 560, height: 48)
        for theme in TaskbarTheme.allCases {
            XCTAssertEqual(
                StartMenuInteraction.frame(
                    bar: bar,
                    visibleScreen: screen,
                    theme: theme,
                    alignment: .center,
                    scalePercent: 150
                ),
                CGRect(x: 225, y: -452, width: 535, height: 422)
            )
        }
    }

    func testSeventyPercentScaleUsesEachStylesBaseWidth() {
        let bar = CGRect(x: 0, y: 0, width: 1000, height: 24)
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        for (theme, width) in [(TaskbarTheme.recommended, 448.0), (.windows10, 448.0), (.windows11, 420.0)] {
            let result = StartMenuInteraction.frame(
                bar: bar,
                visibleScreen: screen,
                theme: theme,
                alignment: .center,
                scalePercent: 70
            )
            XCTAssertEqual(result.width, width, accuracy: 0.001)
            XCTAssertEqual(result.height, 455, accuracy: 0.001)
        }
    }

    func testStartButtonHitTracksTheActualHostWhenItsGroupMoves() {
        let frame = CGRect(x: -400, y: 0, width: 900, height: 40)
        let bar = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let other = NSPanel(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        let host = MenuHostNSView(frame: CGRect(x: 320, y: 0, width: 40, height: 40))
        bar.contentView?.addSubview(host)
        let centered = CGPoint(x: 340, y: 20)
        let leading = CGPoint(x: 20, y: 20)
        XCTAssertTrue(host.containsWindowPoint(centered, in: bar))
        XCTAssertFalse(host.containsWindowPoint(leading, in: bar))
        XCTAssertFalse(host.containsWindowPoint(centered, in: other))
        host.setFrameOrigin(.zero)
        XCTAssertFalse(host.containsWindowPoint(centered, in: bar))
        XCTAssertTrue(host.containsWindowPoint(leading, in: bar))
        host.removeFromSuperview()
        XCTAssertFalse(host.containsWindowPoint(leading, in: bar))
    }

    func testPrimaryClickOnStartButtonGoesThroughItsToggle() {
        XCTAssertFalse(StartMenuInteraction.closesOnClick(insideMenu: false, onStartButton: true, primaryClick: true))
        XCTAssertTrue(StartMenuInteraction.closesOnClick(insideMenu: false, onStartButton: true, primaryClick: false))
    }

    func testClicksInsideKeepMenuAndOtherClicksDismiss() {
        for primary in [true, false] {
            XCTAssertFalse(
                StartMenuInteraction.closesOnClick(insideMenu: true, onStartButton: false, primaryClick: primary)
            )
            XCTAssertTrue(
                StartMenuInteraction.closesOnClick(insideMenu: false, onStartButton: false, primaryClick: primary)
            )
        }
    }

    func testSearchArrowsStayAtResultBoundariesAndTabReturnsToSearchField() {
        let sections = [StartMenuNavigationSection(section: .all, ids: ["a", "b"])]
        let first = StartMenuSelection(section: .all, bundleID: "a")
        let last = StartMenuSelection(section: .all, bundleID: "b")
        let atTop = StartMenuInteraction.move(.up, current: first, sections: sections, searching: true)
        XCTAssertEqual(atTop, first)
        XCTAssertEqual(StartMenuInteraction.move(.down, current: atTop, sections: sections, searching: true), last)
        XCTAssertEqual(StartMenuInteraction.move(.down, current: last, sections: sections, searching: true), last)
        XCTAssertNil(StartMenuInteraction.move(.previousSection, current: first, sections: sections, searching: true))
        XCTAssertNil(StartMenuInteraction.move(.up, current: first, sections: sections, searching: false))
    }

    func testTabCyclesSearchPinnedRecentAndAllWithoutConfusingDuplicateApps() {
        let sections = [
            StartMenuNavigationSection(section: .pinned, ids: ["same", "pin"], columns: 2),
            StartMenuNavigationSection(section: .recent, ids: ["same"]),
            StartMenuNavigationSection(section: .all, ids: ["same", "other"]),
        ]
        var selection: StartMenuSelection?
        for expected in [StartMenuSection.pinned, .recent, .all] {
            selection = StartMenuInteraction.move(.nextSection, current: selection, sections: sections)
            XCTAssertEqual(selection, StartMenuSelection(section: expected, bundleID: "same"))
        }
        selection = StartMenuInteraction.move(.nextSection, current: selection, sections: sections)
        XCTAssertNil(selection)
        for expected in [StartMenuSection.all, .recent, .pinned] {
            selection = StartMenuInteraction.move(.previousSection, current: selection, sections: sections)
            XCTAssertEqual(selection, StartMenuSelection(section: expected, bundleID: "same"))
        }
        XCTAssertNil(StartMenuInteraction.move(.previousSection, current: selection, sections: sections))
        XCTAssertNotEqual(
            StartMenuSelection(section: .pinned, bundleID: "same").scrollID,
            StartMenuSelection(section: .recent, bundleID: "same").scrollID
        )
    }

    func testArrowKeysUseGridColumnsAndReachThePartialLastRow() {
        let sections = [StartMenuNavigationSection(section: .pinned, ids: ["a", "b", "c", "d", "e"], columns: 3)]
        func moved(_ command: StartMenuNavigationCommand, from id: String) -> String? {
            StartMenuInteraction.move(
                command,
                current: StartMenuSelection(section: .pinned, bundleID: id),
                sections: sections
            )?.bundleID
        }
        XCTAssertEqual(moved(.right, from: "a"), "b")
        XCTAssertEqual(moved(.left, from: "b"), "a")
        XCTAssertEqual(moved(.left, from: "a"), "a")
        XCTAssertEqual(moved(.down, from: "a"), "d")
        XCTAssertEqual(moved(.down, from: "c"), "e")
        XCTAssertEqual(moved(.up, from: "e"), "b")
        XCTAssertEqual(moved(.right, from: "e"), "e")
        XCTAssertEqual(moved(.down, from: "e"), "e")
        XCTAssertNil(moved(.up, from: "a"))
    }

    func testVerticalNavigationCrossesVisibleSectionsAndKeepsLastAppSelected() {
        let sections = [
            StartMenuNavigationSection(section: .pinned, ids: ["p0", "p1"], columns: 2),
            StartMenuNavigationSection(section: .recent, ids: ["r0", "r1"]),
            StartMenuNavigationSection(section: .all, ids: ["a0"]),
        ]
        var selection = StartMenuInteraction.move(.down, current: nil, sections: sections)
        XCTAssertEqual(selection, StartMenuSelection(section: .pinned, bundleID: "p0"))
        selection = StartMenuInteraction.move(.down, current: selection, sections: sections)
        XCTAssertEqual(selection, StartMenuSelection(section: .recent, bundleID: "r0"))
        selection = StartMenuInteraction.move(.down, current: selection, sections: sections)
        XCTAssertEqual(selection, StartMenuSelection(section: .recent, bundleID: "r1"))
        selection = StartMenuInteraction.move(.down, current: selection, sections: sections)
        XCTAssertEqual(selection, StartMenuSelection(section: .all, bundleID: "a0"))
        XCTAssertEqual(StartMenuInteraction.move(.down, current: selection, sections: sections), selection)
        selection = StartMenuInteraction.move(.up, current: selection, sections: sections)
        XCTAssertEqual(selection, StartMenuSelection(section: .recent, bundleID: "r1"))
    }

    func testMissingPinsKeepTheirGridPositionsAndKeyboardSkipsThem() {
        func pin(_ id: String) -> StartMenuSelection { StartMenuSelection(section: .pinned, bundleID: id) }
        let recent = StartMenuSelection(section: .recent, bundleID: "recent")
        let sections = [
            StartMenuNavigationSection(
                section: .pinned,
                ids: [nil, "b", "c", "d", nil, "f", nil, nil, nil, nil, "k", nil],
                columns: 3
            ),
            StartMenuNavigationSection(section: .recent, ids: ["recent"]),
        ]
        func move(_ command: StartMenuNavigationCommand, from selection: StartMenuSelection?) -> StartMenuSelection? {
            StartMenuInteraction.move(command, current: selection, sections: sections)
        }
        XCTAssertEqual(move(.nextSection, from: nil), pin("b"))
        XCTAssertEqual(move(.right, from: pin("d")), pin("f"))
        XCTAssertEqual(move(.left, from: pin("f")), pin("d"))
        XCTAssertEqual(move(.down, from: pin("c")), pin("f"))
        XCTAssertEqual(move(.down, from: pin("b")), pin("d"))
        XCTAssertEqual(move(.down, from: pin("f")), pin("k"))
        XCTAssertEqual(move(.up, from: pin("k")), pin("d"))
        XCTAssertEqual(move(.down, from: pin("k")), recent)
        XCTAssertEqual(move(.up, from: recent), pin("k"))
        XCTAssertEqual(StartMenuInteraction.reconciledSelection(pin("removed"), sections: sections), pin("b"))
    }

    func testNavigationSkipsEmptySectionsAndReconcilesRemovedSelection() {
        let sections = [
            StartMenuNavigationSection(section: .pinned, ids: [nil, nil]),
            StartMenuNavigationSection(section: .recent, ids: []),
            StartMenuNavigationSection(section: .all, ids: ["a", "b"]),
        ]
        let all = StartMenuSelection(section: .all, bundleID: "a")
        XCTAssertEqual(StartMenuInteraction.move(.nextSection, current: nil, sections: sections), all)
        XCTAssertEqual(StartMenuInteraction.move(.previousSection, current: nil, sections: sections), all)
        XCTAssertEqual(
            StartMenuInteraction.reconciledSelection(
                StartMenuSelection(section: .all, bundleID: "removed"),
                sections: sections
            ),
            all
        )
        XCTAssertNil(
            StartMenuInteraction.reconciledSelection(
                StartMenuSelection(section: .recent, bundleID: "a"),
                sections: sections
            )
        )
        XCTAssertNil(StartMenuInteraction.move(.down, current: all, sections: []))
        XCTAssertNil(StartMenuInteraction.move(.left, current: nil, sections: sections))
    }

    func testSearchFieldEditorClickClearsSelectionAndFollowsTheFieldsWindow() throws {
        let app = NSApplication.shared
        func window() -> StartMenuClickTestWindow {
            StartMenuClickTestWindow(
                contentRect: NSRect(x: 0, y: 0, width: 500, height: 200),
                styleMask: [.titled],
                backing: .buffered,
                defer: false
            )
        }
        let first = window()
        let second = window()
        let field = StartMenuSearchField.Field(frame: NSRect(x: 20, y: 100, width: 400, height: 30))
        let selectedApp = StartMenuSelection(section: .all, bundleID: "app")
        var selection: StartMenuSelection? = selectedApp
        var focusCalls = 0
        field.focusSearch = {
            selection = nil
            focusCalls += 1
        }
        field.stringValue = "hello"
        first.contentView?.addSubview(field)
        XCTAssertTrue(first.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
        let point = editor.convert(NSPoint(x: 20, y: editor.bounds.midY), to: nil)
        XCTAssertTrue(first.contentView?.hitTest(point) === editor)
        defer {
            field.window?.makeFirstResponder(nil)
            field.removeFromSuperview()
        }

        func click(_ window: NSWindow, at point: NSPoint) throws {
            let event = try XCTUnwrap(
                NSEvent.mouseEvent(
                    with: .leftMouseDown,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                )
            )
            app.sendEvent(event)
        }

        try click(second, at: point)
        try click(first, at: NSPoint(x: 5, y: 5))
        XCTAssertEqual(selection, selectedApp)
        XCTAssertEqual(focusCalls, 0)
        editor.setSelectedRange(NSRange(location: 0, length: field.stringValue.utf16.count))
        try click(first, at: point)
        XCTAssertNil(selection)
        XCTAssertEqual(focusCalls, 1)
        XCTAssertEqual(first.editorMouseDownCount, 1)
        XCTAssertEqual(field.stringValue, "hello")

        first.makeFirstResponder(nil)
        field.removeFromSuperview()
        selection = selectedApp
        try click(first, at: point)
        XCTAssertEqual(selection, selectedApp)
        XCTAssertEqual(focusCalls, 1)
        second.contentView?.addSubview(field)
        XCTAssertTrue(second.makeFirstResponder(field))
        try click(first, at: point)
        XCTAssertEqual(selection, selectedApp)
        try click(second, at: point)
        XCTAssertNil(selection)
        XCTAssertEqual(focusCalls, 2)
        XCTAssertEqual(second.editorMouseDownCount, 1)
    }

    func testSearchFieldLeavesMarkedTextNavigationAndSubmissionToIME() {
        let selectors = [
            #selector(NSResponder.moveDown(_:)), #selector(NSResponder.moveUp(_:)),
            #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)),
            #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertBacktab(_:)),
            #selector(NSResponder.insertNewline(_:)),
        ]
        var commands: [StartMenuNavigationCommand] = []
        var submissions = 0
        let field = StartMenuSearchField(
            text: .constant("ㅎ"),
            fontSize: 13,
            move: {
                commands.append($0)
                return true
            },
            submit: { submissions += 1 },
            focusSearch: {},
            cancel: { _ in false }
        )
        let delegate = field.makeCoordinator()
        let textView = MarkedStartMenuTextView()
        let control = NSSearchField()
        textView.isMarked = true
        for selector in selectors {
            XCTAssertFalse(delegate.control(control, textView: textView, doCommandBy: selector))
        }
        XCTAssertTrue(commands.isEmpty)
        XCTAssertEqual(submissions, 0)

        textView.isMarked = false
        for selector in selectors {
            XCTAssertTrue(delegate.control(control, textView: textView, doCommandBy: selector))
        }
        XCTAssertEqual(commands, [.down, .up, .left, .right, .nextSection, .previousSection])
        XCTAssertEqual(submissions, 1)
    }

    func testSearchFieldDoesNotConsumeNativeCursorEditingCommands() {
        let field = StartMenuSearchField(
            text: .constant("text"),
            fontSize: 13,
            move: { $0 != .left && $0 != .right },
            submit: {},
            focusSearch: {},
            cancel: { _ in false }
        )
        let delegate = field.makeCoordinator()
        for selector in [
            #selector(NSResponder.moveLeft(_:)), #selector(NSResponder.moveRight(_:)),
            #selector(NSResponder.moveLeftAndModifySelection(_:)),
        ] {
            XCTAssertFalse(delegate.control(NSSearchField(), textView: NSTextView(), doCommandBy: selector))
        }
    }

    func testEscapeLeavesMarkedTextToIMEThenClearsSearchBeforeClosing() {
        let search = StartMenuSearch()
        search.query = "ㅎ"
        var closed = false
        let dismiss = { closed = true }
        XCTAssertFalse(search.cancel(hasMarkedText: true, dismiss: dismiss))
        XCTAssertEqual(search.query, "ㅎ")
        XCTAssertFalse(closed)
        XCTAssertTrue(search.cancel(hasMarkedText: false, dismiss: dismiss))
        XCTAssertEqual(search.query, "")
        XCTAssertFalse(closed)
        XCTAssertTrue(search.cancel(hasMarkedText: false, dismiss: dismiss))
        XCTAssertTrue(closed)
    }

    func testAppSelectionPrefersFrontThenVisibleThenMinimizedWindowOfRunningProcess() {
        func record(_ id: String, _ status: WindowStatus, pid: pid_t = 1) -> WindowRecord {
            WindowRecord(
                id: WindowID(rawValue: id),
                appID: AppID(rawValue: "app"),
                pid: pid,
                bundleIdentifier: "app",
                title: id,
                bounds: nil,
                status: status
            )
        }
        func selected(_ windows: [WindowRecord]) -> String? {
            let snapshot = DockSnapshot(
                windows: Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0) }),
                orderedWindowIDs: windows.map(\.id)
            )
            return WindowListMenuPlan.preferredWindow(snapshot: snapshot, bundleID: "app", pid: 1)
        }
        let minimized = record("min", .minimized)
        let hidden = record("hidden", .hidden)
        let visible = record("visible", .inactive)
        let front = record("front", .active)
        let ignored = [record("other", .active, pid: 2), record("closed", .closedPending), record("app-only", .active)]
        XCTAssertNil(selected(ignored))
        XCTAssertEqual(selected(ignored + [minimized]), "min")
        XCTAssertEqual(selected([minimized, hidden]), "hidden")
        XCTAssertEqual(selected([minimized, visible]), "visible")
        XCTAssertEqual(selected([minimized, visible, front]), "front")
    }

    func testNarrowBarDoesNotRestrictMenuWidth() {
        let frame = StartMenuInteraction.frame(
            bar: CGRect(x: 500, y: 0, width: 150, height: 50),
            visibleScreen: CGRect(x: 0, y: 0, width: 1200, height: 800),
            theme: .recommended,
            alignment: .left,
            scalePercent: 100
        )
        XCTAssertEqual(frame, CGRect(x: 500, y: 50, width: 640, height: 650))
    }

    func testFrameFitsSecondaryAndSmallScreens() {
        let secondary = StartMenuInteraction.frame(
            bar: CGRect(x: -200, y: 80, width: 150, height: 40),
            visibleScreen: CGRect(x: -1440, y: 80, width: 1440, height: 880),
            theme: .recommended,
            alignment: .left,
            scalePercent: 100
        )
        XCTAssertEqual(secondary, CGRect(x: -640, y: 120, width: 640, height: 650))
        let small = StartMenuInteraction.frame(
            bar: CGRect(x: 100, y: 0, width: 150, height: 50),
            visibleScreen: CGRect(x: 0, y: 0, width: 500, height: 400),
            theme: .recommended,
            alignment: .left,
            scalePercent: 100
        )
        XCTAssertEqual(small, CGRect(x: 0, y: 50, width: 500, height: 350))
    }
}

private final class MarkedStartMenuTextView: NSTextView {
    var isMarked = false
    override func hasMarkedText() -> Bool { isMarked }
}

/// 실제 커서 위치에 의존하는 AppKit 텍스트 선택 대신 편집기에 도착한 클릭을 확인.
private final class StartMenuClickTestWindow: NSWindow {
    private(set) var editorMouseDownCount = 0

    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown, let contentView,
            contentView.hitTest(contentView.convert(event.locationInWindow, from: nil)) is NSTextView
        else { return }
        editorMouseDownCount += 1
    }
}
