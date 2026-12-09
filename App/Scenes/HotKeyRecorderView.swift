import AppKit
import Carbon.HIToolbox
import SwiftUI

/// 클릭으로 녹음을 시작하고 입력한 단축키를 즉시 전달하는 고정 크기 컨트롤.
/// Esc·재클릭·포커스 상실·설정 창 비활성화 시 취소. 녹음 중에도 높이 유지.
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
        addSubview(label)
        NSLayoutConstraint.activate([
            label.centerXAnchor.constraint(equalTo: centerXAnchor),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 6),
        ])
        refreshChrome()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("HotKeyRecorderNSView is code-only") }

    override var intrinsicContentSize: NSSize { NSSize(width: 132, height: 28) }
    override var acceptsFirstResponder: Bool { true }
    /// 창을 열자마자 녹음되는 상황을 막도록 키 뷰 순회에서 제외. 클릭으로만 시작.
    override var canBecomeKeyView: Bool { false }

    override func mouseDown(with event: NSEvent) {
        if isRecording {
            window?.makeFirstResponder(nil)
        } else {
            window?.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        guard !isRecording else { return true }
        isRecording = true
        onRecordingChange?(true)
        showPrompt()
        refreshChrome()
        return true
    }

    override func resignFirstResponder() -> Bool {
        endRecording()
        return true
    }

    /// 설정 탭 전환·창 닫기 때도 임시 해제한 전역 단축키 복원.
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { endRecording() }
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
        guard isRecording else {
            super.keyDown(with: event)
            return
        }
        handleRecordingKey(event)
    }

    /// 녹음 중에는 메뉴 단축키로 전달되기 전에 입력 소비.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isRecording, event.type == .keyDown else {
            return super.performKeyEquivalent(with: event)
        }
        handleRecordingKey(event)
        return true
    }

    /// 취소·표시 불가 키·유효한 조합을 구분하고 녹음 종료 후 결과 전달.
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

    /// 저장된 단축키 표시로 복귀하고 녹음 강조 해제.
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
            layer?.borderColor = (isRecording ? accent : border).cgColor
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
