import AppKit
import SwiftUI
import XCTest

@MainActor
final class StartMenuInteractionTests: XCTestCase {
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
        func window() -> NSWindow {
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
            func event(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(
                    NSEvent.mouseEvent(
                        with: type,
                        location: point,
                        modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber,
                        context: nil,
                        eventNumber: 1,
                        clickCount: 1,
                        pressure: type == .leftMouseUp ? 0 : 1
                    )
                )
            }
            if window.contentView?.hitTest(point) is NSTextView {
                app.postEvent(try event(.leftMouseUp), atStart: true)
            }
            app.sendEvent(try event(.leftMouseDown))
        }

        try click(second, at: point)
        try click(first, at: NSPoint(x: 5, y: 5))
        XCTAssertEqual(selection, selectedApp)
        XCTAssertEqual(focusCalls, 0)
        editor.setSelectedRange(NSRange(location: 0, length: field.stringValue.utf16.count))
        try click(first, at: point)
        XCTAssertNil(selection)
        XCTAssertEqual(focusCalls, 1)
        XCTAssertEqual(editor.selectedRange().length, 0)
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
            visibleScreen: CGRect(x: 0, y: 0, width: 1200, height: 800)
        )
        XCTAssertEqual(frame, CGRect(x: 500, y: 50, width: 640, height: 650))
    }

    func testFrameFitsSecondaryAndSmallScreens() {
        let secondary = StartMenuInteraction.frame(
            bar: CGRect(x: -200, y: 80, width: 150, height: 40),
            visibleScreen: CGRect(x: -1440, y: 80, width: 1440, height: 880)
        )
        XCTAssertEqual(secondary, CGRect(x: -640, y: 120, width: 640, height: 650))
        let small = StartMenuInteraction.frame(
            bar: CGRect(x: 100, y: 0, width: 150, height: 50),
            visibleScreen: CGRect(x: 0, y: 0, width: 500, height: 400)
        )
        XCTAssertEqual(small, CGRect(x: 0, y: 50, width: 500, height: 350))
    }
}

private final class MarkedStartMenuTextView: NSTextView {
    var isMarked = false
    override func hasMarkedText() -> Bool { isMarked }
}

/// 창을 화면에 띄우지 않고 실제 필드 편집기에 클릭을 전달.
private final class StartMenuClickTestWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown, let contentView,
            let editor = contentView.hitTest(contentView.convert(event.locationInWindow, from: nil)) as? NSTextView
        else { return }
        editor.mouseDown(with: event)
    }
}
