import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 클릭·키보드·접근성 실행으로 입력을 시작하고 단축키를 즉시 전달하는 고정 크기 컨트롤.
/// Esc·재클릭·포커스 상실·설정 창 비활성화 시 취소.
/// 입력 대기 중에도 높이 유지.
/// 첫 응답자로 자신의 입력만 수신하며 performKeyEquivalent에서 ⌘Q·⌘W의 창 명령 실행 차단.
struct HotKeyRecorder: NSViewRepresentable {
    let currentGlyphs: String
    let onRecord: (StoredHotKeyShortcut) -> Void
    /// 지원하지 않는 기능키 등 표시할 수 없는 기본 키의 거절 알림.
    let onRejectKey: () -> Void
    var onRecordingChange: (Bool) -> Void = { _ in }

    func makeNSView(context: Context) -> HotKeyRecorderNSView {
        let view = HotKeyRecorderNSView()
        view.idleGlyphs = currentGlyphs
        view.onRecord = onRecord
        view.onRejectKey = onRejectKey
        view.onRecordingChange = onRecordingChange
        return view
    }

    func updateNSView(_ view: HotKeyRecorderNSView, context: Context) {
        view.idleGlyphs = currentGlyphs
        view.onRecord = onRecord
        view.onRejectKey = onRejectKey
        view.onRecordingChange = onRecordingChange
    }
}

final class HotKeyRecorderNSView: NSView {
    var idleGlyphs: String = "" {
        didSet { if !isRecording { label.stringValue = idleGlyphs } }
    }
    var onRecord: ((StoredHotKeyShortcut) -> Void)?
    var onRejectKey: (() -> Void)?
    var onRecordingChange: ((Bool) -> Void)?

    private let label = NSTextField(labelWithString: "")
    private var isRecording = false
    private var hasKeyboardFocus = false
    private var windowObserver: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 8
        layer?.borderWidth = 1
        label.alignment = .center
        label.font = .systemFont(ofSize: 11.5, weight: .semibold)
        label.lineBreakMode = .byTruncatingTail
        label.translatesAutoresizingMaskIntoConstraints = false
        label.setAccessibilityElement(false)
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel(String(localized: "Press new shortcut…"))
        refreshChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("HotKeyRecorderNSView is code-only") }

    override var intrinsicContentSize: NSSize { NSSize(width: 132, height: 28) }
    override var acceptsFirstResponder: Bool { true }
    override var canBecomeKeyView: Bool { true }

    override func mouseDown(with event: NSEvent) {
        _ = toggleRecording()
    }

    /// Tab으로 포커스만 이동했을 때는 전역 단축키를 해제하거나 입력을 시작하지 않음.
    override func becomeFirstResponder() -> Bool {
        hasKeyboardFocus = true
        refreshChrome()
        return true
    }

    override func resignFirstResponder() -> Bool {
        hasKeyboardFocus = false
        endRecording()
        refreshChrome()
        return true
    }

    override func accessibilityValue() -> Any? { label.stringValue }

    override func accessibilityPerformPress() -> Bool { toggleRecording() }

    private func toggleRecording() -> Bool {
        if isRecording { return window?.makeFirstResponder(nil) ?? false }
        return beginRecording()
    }

    /// 실제로 포커스를 확보한 뒤에만 입력 대기를 시작.
    private func beginRecording() -> Bool {
        guard let window, window.makeFirstResponder(self) else { return false }
        guard !isRecording else { return true }
        isRecording = true
        onRecordingChange?(true)
        showPrompt()
        refreshChrome()
        return true
    }

    /// 설정 탭 전환·창 닫기 때도 임시 해제한 전역 단축키 복원.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window {
            hasKeyboardFocus = false
            endRecording()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = nil
        guard let window else { return }
        windowObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            guard let self, self.isRecording else { return }
            self.window?.makeFirstResponder(nil)
        }
    }

    deinit {
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
    }

    /// 기본 키를 기다리는 동안 현재 누른 보조 키 표시.
    override func flagsChanged(with event: NSEvent) {
        guard isRecording else { return }
        let mods = Self.carbonModifiers(from: event.modifierFlags)
        if mods == 0 {
            showPrompt()
        } else {
            label.stringValue = HotKeyGlyphs.modifierString(carbonModifiers: mods)
        }
    }

    override func keyDown(with event: NSEvent) {
        if !handleKeyEvent(event) { super.keyDown(with: event) }
    }

    /// 입력 대기 중에는 메뉴 단축키보다 먼저 소비하고, 포커스가 있으면 Enter의 기본 버튼 실행도 차단.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        handleKeyEvent(event) || super.performKeyEquivalent(with: event)
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        if isRecording {
            // 입력 시작 키를 길게 눌러도 반복 이벤트를 새 단축키로 저장하지 않음.
            if !event.isARepeat { handleRecordingKey(event) }
            return true
        }
        guard window?.firstResponder === self,
            Self.carbonModifiers(from: event.modifierFlags) == 0,
            [kVK_Space, kVK_Return, kVK_ANSI_KeypadEnter].contains(Int(event.keyCode))
        else { return false }
        return event.isARepeat || beginRecording()
    }

    /// 취소·표시 불가 키·유효한 조합을 구분하고 입력 대기를 끝낸 뒤 결과 전달.
    private func handleRecordingKey(_ event: NSEvent) {
        if Int(event.keyCode) == kVK_Escape {
            window?.makeFirstResponder(nil)
            return
        }
        let mods = Self.carbonModifiers(from: event.modifierFlags)
        guard
            let glyphs = HotKeyGlyphs.display(
                keyCode: UInt32(event.keyCode),
                carbonModifiers: mods,
                charactersIgnoringModifiers: event.charactersIgnoringModifiers
            )
        else {
            window?.makeFirstResponder(nil)
            onRejectKey?()
            return
        }
        let stored = StoredHotKeyShortcut(
            keyCode: UInt32(event.keyCode),
            carbonModifiers: mods,
            glyphs: glyphs
        )
        window?.makeFirstResponder(nil)
        onRecord?(stored)
    }

    /// 저장된 단축키 표시로 복귀하고 입력 대기 강조 해제.
    private func endRecording() {
        guard isRecording else { return }
        isRecording = false
        label.stringValue = idleGlyphs
        refreshChrome()
        onRecordingChange?(false)
    }

    private func showPrompt() {
        label.stringValue = String(localized: "Press new shortcut…")
    }

    /// CGColor는 생성 시 외형에 고정되므로 현재 뷰 외형에서 테두리·배경을 다시 계산.
    private func refreshChrome() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let dark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            let accent = NSColor(srgbRed: 59 / 255, green: 130 / 255, blue: 246 / 255, alpha: 1)
            let border = NSColor(white: dark ? 0.255 : 0.867, alpha: 1)
            let control = NSColor(white: dark ? 0.209 : 0.949, alpha: 1)
            layer?.borderColor = (isRecording || hasKeyboardFocus ? accent : border).cgColor
            layer?.backgroundColor = (isRecording ? accent.withAlphaComponent(0.1) : control).cgColor
            label.textColor = isRecording ? accent : NSColor(white: dark ? 0.941 : 0.133, alpha: 1)
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshChrome()
    }

    /// 저장 형식과 Carbon 단축키 등록에 사용하는 보조 키 비트로 변환.
    private static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mods: UInt32 = 0
        if flags.contains(.command) { mods |= UInt32(cmdKey) }
        if flags.contains(.shift) { mods |= UInt32(shiftKey) }
        if flags.contains(.option) { mods |= UInt32(optionKey) }
        if flags.contains(.control) { mods |= UInt32(controlKey) }
        return mods
    }
}
