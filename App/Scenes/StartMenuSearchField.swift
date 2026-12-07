import AppKit
import SwiftUI

struct StartMenuSearchField: NSViewRepresentable {
    @Binding var text: String
    let fontSize: CGFloat
    let move: (StartMenuNavigationCommand) -> Bool
    let submit: () -> Void
    let focusSearch: () -> Void
    let cancel: (Bool) -> Bool

    final class Field: NSSearchField {
        var focusSearch: (() -> Void)?
        private var mouseMonitor: Any?

        /// 메뉴가 키 창이 된 뒤 같은 창에 연결된 검색 필드에만 입력 포커스 부여.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
            mouseMonitor = nil
            guard let window else { return }
            // 편집 중 클릭은 필드 대신 내부 NSTextView로 전달되므로 창 이벤트에서 함께 처리.
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window,
                    self.bounds.contains(self.convert(event.locationInWindow, from: nil))
                else { return event }
                self.focusSearch?()
                return event
            }
            window.initialFirstResponder = self
            DispatchQueue.main.async { [weak self, weak window] in
                guard let self, let window, self.window === window, window.isKeyWindow else { return }
                window.makeFirstResponder(self)
            }
        }

        deinit {
            if let mouseMonitor { NSEvent.removeMonitor(mouseMonitor) }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.placeholderString = String(localized: "Search apps")
        field.setAccessibilityLabel(String(localized: "Search apps"))
        field.delegate = context.coordinator
        field.focusSearch = focusSearch
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.focusSearch = focusSearch
        field.font = .systemFont(ofSize: fontSize)
        if field.stringValue != text { field.stringValue = text }
    }

    final class Coordinator: NSObject, NSSearchFieldDelegate {
        var parent: StartMenuSearchField
        init(_ parent: StartMenuSearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSSearchField else { return }
            parent.text = field.stringValue
        }

        /// IME 조합 중에는 기본 편집 동작을 유지하고 완료된 입력만 메뉴 명령으로 처리.
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) {
                let handled = parent.cancel(textView.hasMarkedText())
                if handled, textView.string != parent.text { textView.string = parent.text }
                return handled
            }
            guard !textView.hasMarkedText() else { return false }
            switch selector {
            case #selector(NSResponder.moveDown(_:)): return parent.move(.down)
            case #selector(NSResponder.moveUp(_:)): return parent.move(.up)
            case #selector(NSResponder.moveLeft(_:)): return parent.move(.left)
            case #selector(NSResponder.moveRight(_:)): return parent.move(.right)
            case #selector(NSResponder.insertTab(_:)): return parent.move(.nextSection)
            case #selector(NSResponder.insertBacktab(_:)): return parent.move(.previousSection)
            case #selector(NSResponder.insertNewline(_:)): parent.submit()
            default: return false
            }
            return true
        }
    }
}
