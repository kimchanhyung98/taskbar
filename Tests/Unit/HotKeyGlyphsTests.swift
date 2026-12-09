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
        XCTAssertTrue(window.makeFirstResponder(recorder))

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
        XCTAssertTrue(window.makeFirstResponder(recorder))
        recorder.keyDown(with: keyEvent(code: kVK_Escape, characters: "\u{1b}"))
        XCTAssertEqual(recording, [true, false])

        XCTAssertTrue(window.makeFirstResponder(recorder))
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
        XCTAssertTrue(window.makeFirstResponder(recorder))

        window.contentView = nil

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
        modifiers: NSEvent.ModifierFlags = []
    ) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown,
            location: .zero,
            modifierFlags: modifiers,
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            characters: characters,
            charactersIgnoringModifiers: characters,
            isARepeat: false,
            keyCode: UInt16(code)
        )!
    }
}
