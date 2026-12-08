import Carbon.HIToolbox
import Foundation

/// 입력 시점의 키 문자로 표시 문자열 구성. 표시할 때 키보드 레이아웃을 다시 조회하지 않음.
/// 완성한 문자열은 StoredHotKeyShortcut.glyphs에 저장해 레이아웃 변경에도 표시 유지.
enum HotKeyGlyphs {
    /// macOS 메뉴의 표준 순서인 ⌃⌥⇧⌘로 조합키 표시.
    static func modifierString(carbonModifiers: UInt32) -> String {
        var out = ""
        if carbonModifiers & UInt32(controlKey) != 0 { out += "⌃" }
        if carbonModifiers & UInt32(optionKey) != 0 { out += "⌥" }
        if carbonModifiers & UInt32(shiftKey) != 0 { out += "⇧" }
        if carbonModifiers & UInt32(cmdKey) != 0 { out += "⌘" }
        return out
    }

    /// 알려진 특수 키 또는 출력 가능한 문자를 사용하고, 표시할 수 없으면 nil 반환.
    static func keyString(keyCode: UInt32, charactersIgnoringModifiers: String?) -> String? {
        if let known = specialKeyNames[keyCode] { return known }
        guard let raw = charactersIgnoringModifiers, let scalar = raw.unicodeScalars.first else {
            return nil
        }
        // U+F700 이상의 기능 키 문자와 제어 문자는 명시된 특수 키 표에 있는 경우만 허용.
        guard scalar.value < 0xF700, !CharacterSet.controlCharacters.contains(scalar) else {
            return nil
        }
        let key = raw.uppercased()
        return key.isEmpty ? nil : key
    }

    /// 조합키와 주 키를 결합하며 주 키를 표시할 수 없으면 nil 반환.
    static func display(keyCode: UInt32, carbonModifiers: UInt32, charactersIgnoringModifiers: String?) -> String? {
        guard let key = keyString(keyCode: keyCode, charactersIgnoringModifiers: charactersIgnoringModifiers) else {
            return nil
        }
        return modifierString(carbonModifiers: carbonModifiers) + key
    }

    private static let specialKeyNames: [UInt32: String] = [
        UInt32(kVK_LeftArrow): "←",
        UInt32(kVK_RightArrow): "→",
        UInt32(kVK_DownArrow): "↓",
        UInt32(kVK_UpArrow): "↑",
        UInt32(kVK_Space): "Space",
        UInt32(kVK_Return): "↩",
        UInt32(kVK_ANSI_KeypadEnter): "⌤",
        UInt32(kVK_Tab): "⇥",
        UInt32(kVK_Home): "↖",
        UInt32(kVK_End): "↘",
        UInt32(kVK_PageUp): "⇞",
        UInt32(kVK_PageDown): "⇟",
        UInt32(kVK_F1): "F1", UInt32(kVK_F2): "F2", UInt32(kVK_F3): "F3",
        UInt32(kVK_F4): "F4", UInt32(kVK_F5): "F5", UInt32(kVK_F6): "F6",
        UInt32(kVK_F7): "F7", UInt32(kVK_F8): "F8", UInt32(kVK_F9): "F9",
        UInt32(kVK_F10): "F10", UInt32(kVK_F11): "F11", UInt32(kVK_F12): "F12",
    ]
}
