import AppKit
import UniformTypeIdentifiers

/// 고정 앱과 창 작업의 드래그 형식을 분리해 영역 사이의 잘못된 재정렬 방지.
enum StripDragArea {
    case pinned, tasks

    var contentType: UTType {
        switch self {
        case .pinned: return UTType(exportedAs: "io.github.kimchanhyung98.taskbar.reorder.pin")
        case .tasks: return UTType(exportedAs: "io.github.kimchanhyung98.taskbar.reorder.task")
        }
    }
}

/// 프로세스 내부 드래그의 원본 영역·작업·화면 정보.
struct DragPayload {
    let area: StripDragArea
    let id: String
    let bundleID: String
    let item: StripItem?
    let surface: String
    var allowsDisplayMove = true
}

/// 한 번에 하나의 내부 드래그를 유지하고 화면 간 작업 이동을 전달.
@MainActor
final class DragController: ObservableObject {
    @Published private(set) var draggingPayload: DragPayload?
    var onCrossStripDrop: ((DragPayload, String) -> Void)?
    private var releaseTimer: Timer?
    private var hasSeenRelease = false

    /// 이전 드래그를 해제한 뒤 자체 프로세스에서만 읽을 수 있는 드롭 형식 등록.
    func begin(_ payload: DragPayload) -> NSItemProvider {
        cancelDrag()
        draggingPayload = payload
        let provider = NSItemProvider()
        provider.registerDataRepresentation(
            forTypeIdentifier: payload.area.contentType.identifier,
            visibility: .ownProcess
        ) { complete in
            complete(Data(), nil)
            return nil
        }

        // SwiftUI는 바 밖에서 취소한 드래그의 종료 콜백을 제공하지 않음.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.releaseTimer === timer else { return }
                // 마우스를 놓은 이벤트와 같은 루프에서 performDrop보다 먼저 상태를 지우지 않음.
                if NSEvent.pressedMouseButtons & 1 == 0 {
                    if self.hasSeenRelease { self.cancelDrag() } else { self.hasSeenRelease = true }
                }
            }
        }
        releaseTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        return provider
    }

    /// 같은 영역의 유효한 항목만 재정렬하고 다른 화면으로 옮긴 창 작업은 별도 전달.
    func drop(
        in area: StripDragArea,
        surface: String,
        displayUUID: String?,
        validIDs: [String],
        pinnedOrderLocked: Bool,
        reorder: (String) -> Void
    ) -> Bool {
        guard let payload = draggingPayload, payload.area == area, validIDs.contains(payload.id) else { return false }
        defer { cancelDrag() }
        // 드래그를 시작한 뒤 다른 화면이나 설정에서 잠근 경우에도 순서를 보존.
        if area == .pinned && pinnedOrderLocked { return false }
        if area == .tasks && payload.surface != surface && !payload.allowsDisplayMove { return false }
        reorder(payload.id)
        if area == .tasks, payload.surface != surface, let displayUUID {
            onCrossStripDrop?(payload, displayUUID)
        }
        return true
    }

    func canDropTaskFromAnotherSurface(on surface: String) -> Bool {
        guard let payload = draggingPayload else { return false }
        return payload.area == .tasks && payload.surface != surface && payload.allowsDisplayMove
    }

    /// 가운데 정렬로 비어 있는 바 여백에서는 다른 화면의 창만 옮기고 순서를 바꾸지 않는다.
    func dropOnDisplayMargin(surface: String, displayUUID: String, validIDs: [String]) -> Bool {
        guard canDropTaskFromAnotherSurface(on: surface) else { return false }
        return drop(
            in: .tasks,
            surface: surface,
            displayUUID: displayUUID,
            validIDs: validIDs,
            pinnedOrderLocked: false
        ) { _ in }
    }

    /// 드롭 완료·취소 뒤 감시 타이머와 임시 드래그 상태를 함께 해제.
    func cancelDrag() {
        releaseTimer?.invalidate()
        releaseTimer = nil
        hasSeenRelease = false
        if draggingPayload != nil { draggingPayload = nil }
    }
}
