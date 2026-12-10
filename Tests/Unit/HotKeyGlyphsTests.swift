import AppKit
import Carbon.HIToolbox
import XCTest

final class HotKeyGlyphsTests: XCTestCase {
    func testModifierOrderIsControlOptionShiftCommand() {
        XCTAssertEqual(
            HotKeyGlyphs.modifierString(carbonModifiers: UInt32(cmdKey | shiftKey | optionKey | controlKey)),
            "⌃⌥⇧⌘"
        )
        XCTAssertEqual(HotKeyGlyphs.modifierString(carbonModifiers: UInt32(cmdKey | optionKey)), "⌥⌘")
        XCTAssertEqual(HotKeyGlyphs.modifierString(carbonModifiers: 0), "")
    }

    func testSpecialKeysUseTheTable() {
        XCTAssertEqual(HotKeyGlyphs.keyString(keyCode: UInt32(kVK_LeftArrow), charactersIgnoringModifiers: nil), "←")
        XCTAssertEqual(HotKeyGlyphs.keyString(keyCode: UInt32(kVK_Space), charactersIgnoringModifiers: " "), "Space")
        XCTAssertEqual(HotKeyGlyphs.keyString(keyCode: UInt32(kVK_F5), charactersIgnoringModifiers: "\u{F708}"), "F5")
        // 제어 문자 필터보다 특수 키 표 우선. Return의 \r도 표에 등록된 기호로 변환.
        XCTAssertEqual(HotKeyGlyphs.keyString(keyCode: UInt32(kVK_Return), charactersIgnoringModifiers: "\r"), "↩")
    }

    func testPrintableCharactersUppercase() {
        XCTAssertEqual(HotKeyGlyphs.keyString(keyCode: UInt32(kVK_ANSI_D), charactersIgnoringModifiers: "d"), "D")
        XCTAssertEqual(HotKeyGlyphs.keyString(keyCode: UInt32(kVK_ANSI_7), charactersIgnoringModifiers: "7"), "7")
    }

    func testUnrepresentableKeysReturnNil() {
        XCTAssertNil(HotKeyGlyphs.keyString(keyCode: 9999, charactersIgnoringModifiers: nil))
        XCTAssertNil(HotKeyGlyphs.keyString(keyCode: 9999, charactersIgnoringModifiers: ""))
        XCTAssertNil(
            HotKeyGlyphs.keyString(keyCode: UInt32(kVK_F13), charactersIgnoringModifiers: "\u{F710}"),
            "대응표에 없는 전용 영역 기능 키 문자는 무시한다"
        )
    }

    func testDisplayComposesDefaultShortcut() {
        XCTAssertEqual(
            HotKeyGlyphs.display(
                keyCode: UInt32(kVK_ANSI_D),
                carbonModifiers: UInt32(optionKey | shiftKey | cmdKey),
                charactersIgnoringModifiers: "d"
            ),
            "⌥⇧⌘D"
        )
        XCTAssertNil(
            HotKeyGlyphs.display(keyCode: 9999, carbonModifiers: UInt32(cmdKey), charactersIgnoringModifiers: nil)
        )
    }

    @MainActor
    func testRecorderRestoresHotKeysBeforeApplyingTheNewShortcut() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var events: [String] = []
        recorder.onRecordingChange = { events.append($0 ? "begin" : "end") }
        recorder.onRecord = {
            XCTAssertEqual($0.keyCode, UInt32(kVK_ANSI_K))
            XCTAssertEqual($0.carbonModifiers, UInt32(cmdKey | controlKey))
            events.append("record")
        }
        recorder.mouseDown(with: clickEvent())

        XCTAssertTrue(
            recorder.performKeyEquivalent(
                with: keyEvent(code: kVK_ANSI_K, characters: "k", modifiers: [.command, .control])
            )
        )

        XCTAssertEqual(events, ["begin", "end", "record"])
        window.makeFirstResponder(nil)
        XCTAssertEqual(events, ["begin", "end", "record"])
    }

    @MainActor
    func testRecorderEscapeAndWindowDeactivationCancelWithoutSaving() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var recording: [Bool] = []
        recorder.onRecordingChange = { recording.append($0) }
        recorder.onRecord = { _ in XCTFail("cancel must not save a shortcut") }
        recorder.mouseDown(with: clickEvent())
        recorder.keyDown(with: keyEvent(code: kVK_Escape, characters: "\u{1b}"))
        XCTAssertEqual(recording, [true, false])

        recorder.mouseDown(with: clickEvent())
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
        XCTAssertEqual(recording, [true, false, true, false])
    }

    @MainActor
    func testRemovingRecorderRestoresHotKeysWithoutSaving() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var recording: [Bool] = []
        recorder.onRecordingChange = { recording.append($0) }
        recorder.onRecord = { _ in XCTFail("removing the recorder must cancel") }
        recorder.mouseDown(with: clickEvent())

        window.contentView = nil

        XCTAssertEqual(recording, [true, false])
    }

    @MainActor
    func testRecorderAcceptsTabFocusWithoutStartingInput() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var recording: [Bool] = []
        recorder.onRecordingChange = { recording.append($0) }
        let container = NSView(frame: window.contentView!.bounds)
        let previous = NSTextField(frame: NSRect(x: 0, y: 30, width: 100, height: 24))
        window.contentView = container
        container.addSubview(previous)
        container.addSubview(recorder)
        previous.nextKeyView = recorder

        XCTAssertTrue(recorder.canBecomeKeyView)
        XCTAssertTrue(window.makeFirstResponder(previous))
        // 공유 편집기가 Tab을 처리해 원래 텍스트 필드의 다음 키 뷰로 이동하도록 전달.
        window.firstResponder?.keyDown(
            with: keyEvent(code: kVK_Tab, characters: "\t", windowNumber: window.windowNumber)
        )

        XCTAssertTrue(window.firstResponder === recorder)
        XCTAssertTrue(recording.isEmpty)
    }

    @MainActor
    func testRecorderSpaceAndEnterStartInputOnlyWhenFocused() {
        for (code, characters) in [(kVK_Space, " "), (kVK_Return, "\r"), (kVK_ANSI_KeypadEnter, "\u{3}")] {
            let (window, recorder) = makeRecorderWindow()
            defer { window.close() }
            var recording: [Bool] = []
            recorder.onRecordingChange = { recording.append($0) }
            recorder.onRecord = { _ in XCTFail("입력 시작 키를 단축키로 저장하면 안 된다") }
            let modifiers: NSEvent.ModifierFlags = code == kVK_ANSI_KeypadEnter ? [.numericPad] : []
            let event = keyEvent(code: code, characters: characters, modifiers: modifiers)
            _ = recorder.performKeyEquivalent(with: event)
            XCTAssertTrue(recording.isEmpty)
            XCTAssertTrue(window.makeFirstResponder(recorder))
            XCTAssertTrue(recording.isEmpty)
            _ = recorder.performKeyEquivalent(with: keyEvent(code: code, characters: characters, modifiers: [.command]))
            XCTAssertTrue(recording.isEmpty)

            XCTAssertTrue(recorder.performKeyEquivalent(with: event))
            XCTAssertEqual(recording, [true])
            recorder.keyDown(with: keyEvent(code: code, characters: characters, modifiers: modifiers, isARepeat: true))
            XCTAssertTrue(
                recorder.performKeyEquivalent(
                    with: keyEvent(code: code, characters: characters, modifiers: modifiers, isARepeat: true)
                )
            )
            XCTAssertEqual(recording, [true])
            recorder.keyDown(with: keyEvent(code: kVK_Escape, characters: "\u{1b}"))
            XCTAssertEqual(recording, [true, false])
        }
    }

    @MainActor
    func testRecorderKeyDownStartsInputAndFocusLossCancelsIt() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var recording: [Bool] = []
        recorder.onRecordingChange = { recording.append($0) }
        recorder.onRecord = { _ in XCTFail("포커스 상실은 단축키를 저장하면 안 된다") }
        XCTAssertTrue(window.makeFirstResponder(recorder))
        recorder.keyDown(with: keyEvent(code: kVK_Space, characters: " "))
        XCTAssertEqual(recording, [true])

        XCTAssertTrue(window.makeFirstResponder(nil))

        XCTAssertEqual(recording, [true, false])
    }

    @MainActor
    func testRecorderClickStartsFromKeyboardFocusAndSecondClickCancels() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var recording: [Bool] = []
        recorder.onRecordingChange = { recording.append($0) }
        recorder.onRecord = { _ in XCTFail("재클릭은 단축키를 저장하면 안 된다") }
        XCTAssertTrue(window.makeFirstResponder(recorder))
        XCTAssertTrue(recording.isEmpty)

        recorder.mouseDown(with: clickEvent())
        XCTAssertEqual(recording, [true])
        recorder.mouseDown(with: clickEvent())

        XCTAssertEqual(recording, [true, false])
    }

    @MainActor
    func testRecorderAccessibilityPressStartsAndCancelsInputWithCurrentValue() {
        let (window, recorder) = makeRecorderWindow()
        defer { window.close() }
        var recording: [Bool] = []
        recorder.idleGlyphs = "⌃⌘K"
        recorder.onRecordingChange = { recording.append($0) }
        recorder.onRecord = { _ in XCTFail("접근성 실행은 단축키를 저장하면 안 된다") }

        XCTAssertTrue(recorder.isAccessibilityElement())
        XCTAssertEqual(recorder.accessibilityRole(), .button)
        XCTAssertEqual(recorder.accessibilityLabel(), String(localized: "Press new shortcut…"))
        XCTAssertEqual(recorder.accessibilityValue() as? String, "⌃⌘K")
        XCTAssertTrue(recorder.accessibilityPerformPress())
        XCTAssertTrue(window.firstResponder === recorder)
        XCTAssertEqual(recording, [true])
        XCTAssertEqual(recorder.accessibilityValue() as? String, String(localized: "Press new shortcut…"))

        XCTAssertTrue(recorder.accessibilityPerformPress())

        XCTAssertEqual(recording, [true, false])
        XCTAssertEqual(recorder.accessibilityValue() as? String, "⌃⌘K")
        window.contentView = nil
        XCTAssertFalse(recorder.accessibilityPerformPress())
        XCTAssertEqual(recording, [true, false])
    }

    @MainActor
    private func makeRecorderWindow() -> (NSWindow, HotKeyRecorderNSView) {
        _ = NSApplication.shared
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 60),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        let recorder = HotKeyRecorderNSView(frame: .zero)
        window.contentView = recorder
        return (window, recorder)
    }

    private func keyEvent(
        code: Int,
        characters: String,
        modifiers: NSEvent.ModifierFlags = [],
        isARepeat: Bool = false,
        windowNumber: Int = 0
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: windowNumber,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: isARepeat,
            keyCode: UInt16(code)
        )!
    }

    private func clickEvent() -> NSEvent {
        NSEvent.mouseEvent(
            with: .leftMouseDown,
            location: .zero,
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!
    }
}
