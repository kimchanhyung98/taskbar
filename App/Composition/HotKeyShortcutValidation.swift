import Carbon.HIToolbox
import Foundation

/// 단축키 입력 거부 사유. 설정 화면에서 원인별 안내를 선택하는 값.
enum HotKeyShortcutRejection: Equatable {
    /// ⌘·⌃·⌥ 없이 Shift만 누르거나 조합키가 없는 경우.
    case missingPrimaryModifier
    /// macOS 15에서 동작이 불안정한 Option 단독 또는 Option+Shift 조합(FB15168205).
    case unreliableModifiers
    /// Command 없는 Control+Option은 VoiceOver용, 정확히 Option+Command+D는 시스템 Dock용으로 예약.
    case reservedBySystem
    /// 입력 취소에 사용하는 Escape·Delete·Forward Delete는 주 키로 사용 금지.
    case forbiddenKey
}

/// Taskbar 전역 단축키로 등록할 수 있는 조합을 판정. 등록은 GlobalHotKeyMonitor에서 처리.
enum HotKeyShortcutValidation {
    /// 취소용 키·불안정 조합·시스템 예약 조합을 제외하고 등록 가능한 입력만 허용.
    static func validate(keyCode: UInt32, carbonModifiers: UInt32) -> HotKeyShortcutRejection? {
        let cmd = UInt32(cmdKey)
        let opt = UInt32(optionKey)
        let ctl = UInt32(controlKey)
        let shf = UInt32(shiftKey)

        let forbiddenKeys: Set<UInt32> = [
            UInt32(kVK_Escape),
            UInt32(kVK_Delete),
            UInt32(kVK_ForwardDelete),
        ]
        if forbiddenKeys.contains(keyCode) { return .forbiddenKey }

        if carbonModifiers & (cmd | ctl | opt) == 0 { return .missingPrimaryModifier }
        if carbonModifiers == opt || carbonModifiers == (opt | shf) { return .unreliableModifiers }
        // VoiceOver의 Control+Option 영역만 제외하며 Command를 함께 누른 조합은 허용.
        if carbonModifiers & ctl != 0, carbonModifiers & opt != 0, carbonModifiers & cmd == 0 {
            return .reservedBySystem
        }
        if carbonModifiers == (opt | cmd), keyCode == UInt32(kVK_ANSI_D) { return .reservedBySystem }
        return nil
    }
}
