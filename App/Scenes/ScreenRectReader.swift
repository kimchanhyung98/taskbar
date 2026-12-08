import AppKit
import SwiftUI

protocol ScreenRectDeliveryTask: AnyObject {
    func cancel()
}

protocol ScreenRectDeliveryScheduling: AnyObject {
    @discardableResult
    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScreenRectDeliveryTask
}

private final class MainQueueScreenRectDeliveryScheduler: ScreenRectDeliveryScheduling {
    static let shared = MainQueueScreenRectDeliveryScheduler()

    @discardableResult
    func schedule(after delay: TimeInterval, _ action: @escaping () -> Void) -> ScreenRectDeliveryTask {
        let work = DispatchWorkItem(block: action)
        if delay > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        } else {
            DispatchQueue.main.async(execute: work)
        }
        return work
    }
}

extension DispatchWorkItem: ScreenRectDeliveryTask {}

/// SwiftUI 호스트의 프레임을 AppKit 화면 좌표로 읽어 변경된 값만 순서대로 전달.
/// layout 중 SwiftUI 상태를 동기로 변경하지 않도록 메인 큐에서 비동기 전달.
struct ScreenRectReader: NSViewRepresentable {
    var scheduler: ScreenRectDeliveryScheduling = MainQueueScreenRectDeliveryScheduler.shared
    let onChange: (CGRect) -> Void

    func makeNSView(context: Context) -> NSView {
        TrackingView(scheduler: scheduler, onChange: onChange)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let view = nsView as? TrackingView else { return }
        view.update(onChange: onChange)
        view.report()
    }

    /// 해체된 뷰의 지연 좌표가 새 UI 상태를 덮어쓰지 않도록 예약 취소.
    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? TrackingView)?.cancelPendingDelivery()
    }

    final class TrackingView: NSView {
        private let scheduler: ScreenRectDeliveryScheduling
        private var onChange: (CGRect) -> Void
        private var lastQueuedImmediateRect: CGRect?
        private var lastReported: CGRect?
        private var pendingTasks: [UUID: ScreenRectDeliveryTask] = [:]
        private var deliveryGeneration: UInt64 = 0
        /// 현재 호스트 창의 이동·화면 변경 관찰자.
        private var windowObservers: [NSObjectProtocol] = []

        init(
            scheduler: ScreenRectDeliveryScheduling = MainQueueScreenRectDeliveryScheduler.shared,
            onChange: @escaping (CGRect) -> Void
        ) {
            self.scheduler = scheduler
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { fatalError() }

        deinit {
            for task in pendingTasks.values { task.cancel() }
            windowObservers.forEach(NotificationCenter.default.removeObserver)
        }

        func update(onChange: @escaping (CGRect) -> Void) {
            self.onChange = onChange
        }

        /// 창 변경 시 관찰 대상을 교체하고 창에서 빠진 뷰의 지연 전달 취소.
        override func viewDidMoveToWindow() {
            observeWindowMovement()
            guard window != nil else {
                cancelPendingDelivery()
                return
            }
            report()
        }

        /// 레이아웃이 유지되는 패널 이동·화면 전환에서도 화면 좌표 갱신.
        /// 관찰자는 현재 호스트 창에만 연결하고 창 이탈 시 해제.
        private func observeWindowMovement() {
            windowObservers.forEach(NotificationCenter.default.removeObserver)
            windowObservers = []
            guard let window else { return }
            let center = NotificationCenter.default
            for name in [NSWindow.didMoveNotification, NSWindow.didChangeScreenNotification] {
                windowObservers.append(
                    center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                        self?.report()
                    }
                )
            }
        }

        override func layout() {
            super.layout()
            report()
        }

        /// 창에 연결된 동안 현재 뷰 영역을 화면 좌표로 변환.
        func report() {
            guard let window else { return }
            enqueue(window.convertToScreen(convert(bounds, to: nil)))
        }

        /// 연속 중복을 제외하고 서로 다른 좌표를 전달 순서대로 예약.
        func enqueue(_ rect: CGRect) {
            guard rect != lastQueuedImmediateRect else { return }
            lastQueuedImmediateRect = rect
            schedule(after: 0) { [weak self] in self?.deliverIfChanged(rect) }
        }

        /// 이전 세대의 작업을 무효화하고 재연결 시 같은 좌표의 예약 허용.
        func cancelPendingDelivery() {
            cancelScheduledTasks(incrementGeneration: true)
            lastQueuedImmediateRect = nil
        }

        /// 취소를 무시하고 실행된 작업도 세대 비교로 차단.
        private func schedule(after delay: TimeInterval, action: @escaping () -> Void) {
            let id = UUID()
            let generation = deliveryGeneration
            let task = scheduler.schedule(after: delay) { [weak self] in
                guard let self else { return }
                self.pendingTasks.removeValue(forKey: id)
                guard self.deliveryGeneration == generation else { return }
                action()
            }
            pendingTasks[id] = task
        }

        private func cancelScheduledTasks(incrementGeneration: Bool) {
            for task in pendingTasks.values { task.cancel() }
            pendingTasks.removeAll()
            if incrementGeneration { deliveryGeneration &+= 1 }
        }

        /// 마지막으로 전달한 값과 다를 때만 SwiftUI 상태 갱신 요청.
        private func deliverIfChanged(_ rect: CGRect) {
            guard rect != lastReported else { return }
            lastReported = rect
            onChange(rect)
        }
    }
}
