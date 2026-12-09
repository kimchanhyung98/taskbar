import Carbon.HIToolbox
import XCTest

final class HotKeyShortcutValidationTests: XCTestCase {
    private func validate(_ keyCode: Int, _ modifiers: UInt32) -> HotKeyShortcutRejection? {
        HotKeyShortcutValidation.validate(keyCode: UInt32(keyCode), carbonModifiers: modifiers)
    }

    func testAcceptsCommonCombinations() {
        XCTAssertNil(validate(kVK_ANSI_D, UInt32(optionKey | shiftKey | cmdKey)), "기본 단축키 ⌥⇧⌘D를 사용할 수 있어야 한다")
        XCTAssertNil(validate(kVK_ANSI_K, UInt32(controlKey | cmdKey)))
        XCTAssertNil(validate(kVK_F5, UInt32(cmdKey)))
        XCTAssertNil(validate(kVK_ANSI_F, UInt32(controlKey | optionKey | cmdKey)), "⌃⌥에 ⌘를 더한 조합은 허용한다")
    }

    func testRejectsMissingPrimaryModifier() {
        XCTAssertEqual(validate(kVK_ANSI_A, 0), .missingPrimaryModifier)
        XCTAssertEqual(validate(kVK_ANSI_A, UInt32(shiftKey)), .missingPrimaryModifier, "⇧만 누르면 기본 수정 키가 없다")
    }

    func testRejectsUnreliableOptionOnlyModifiers() {
        XCTAssertEqual(validate(kVK_ANSI_A, UInt32(optionKey)), .unreliableModifiers)
        XCTAssertEqual(validate(kVK_ANSI_A, UInt32(optionKey | shiftKey)), .unreliableModifiers)
    }

    func testRejectsSystemReservedCombinations() {
        XCTAssertEqual(
            validate(kVK_ANSI_F, UInt32(controlKey | optionKey)),
            .reservedBySystem,
            "⌘ 없는 ⌃⌥ 조합은 VoiceOver가 사용한다"
        )
        XCTAssertEqual(
            validate(kVK_ANSI_D, UInt32(optionKey | cmdKey)),
            .reservedBySystem,
            "⌥⌘D는 macOS의 Dock 표시 전환 단축키다"
        )
        XCTAssertNil(validate(kVK_ANSI_E, UInt32(optionKey | cmdKey)), "⌥⌘E는 Dock 표시 단축키와 겹치지 않는다")
    }

    func testRejectsForbiddenKeysRegardlessOfModifiers() {
        XCTAssertEqual(validate(kVK_Escape, UInt32(cmdKey)), .forbiddenKey)
        XCTAssertEqual(validate(kVK_Delete, UInt32(optionKey | cmdKey)), .forbiddenKey)
        XCTAssertEqual(validate(kVK_ForwardDelete, UInt32(controlKey)), .forbiddenKey)
    }
}
