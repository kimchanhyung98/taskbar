import AppKit
import XCTest

@MainActor
final class DragControllerTests: XCTestCase {
    func testPinnedDropStaysInPinnedList() {
        let controller = DragController()
        let provider = controller.begin(.init(area: .pinned, id: "app", bundleID: "app", item: nil, surface: "A"))
        XCTAssertTrue(provider.hasItemConformingToTypeIdentifier(StripDragArea.pinned.contentType.identifier))
        XCTAssertFalse(provider.hasItemConformingToTypeIdentifier(StripDragArea.tasks.contentType.identifier))
        XCTAssertFalse(
            controller.drop(in: .tasks, surface: "B", displayUUID: "B", validIDs: ["app"], pinnedOrderLocked: false) {
                _ in XCTFail()
            }
        )
        controller.onCrossStripDrop = { _, _ in XCTFail("고정 앱을 다른 화면의 작업으로 이동") }
        XCTAssertTrue(
            controller.drop(in: .pinned, surface: "B", displayUUID: "B", validIDs: ["app"], pinnedOrderLocked: false) {
                XCTAssertEqual($0, "app")
            }
        )
        XCTAssertNil(controller.draggingPayload)
    }

    func testLockDuringDragRejectsLatePinDropButStillAllowsTaskReordering() {
        let controller = DragController()
        _ = controller.begin(.init(area: .pinned, id: "app", bundleID: "app", item: nil, surface: "A"))
        XCTAssertFalse(
            controller.drop(in: .pinned, surface: "B", displayUUID: "B", validIDs: ["app"], pinnedOrderLocked: true) {
                _ in XCTFail("잠근 뒤 도착한 드롭이 고정 순서를 변경함")
            }
        )
        XCTAssertNil(controller.draggingPayload)
        _ = controller.begin(.init(area: .tasks, id: "task", bundleID: "app", item: nil, surface: "A"))
        var moved: String?
        XCTAssertTrue(
            controller.drop(in: .tasks, surface: "A", displayUUID: "A", validIDs: ["task"], pinnedOrderLocked: true) {
                moved = $0
            }
        )
        XCTAssertEqual(moved, "task")
    }

    func testDropOntoEmptyDisplayUsesGlobalInventory() {
        let controller = DragController()
        _ = controller.begin(.init(area: .tasks, id: "task", bundleID: "app", item: nil, surface: "A"))
        var destination: String?
        controller.onCrossStripDrop = { payload, display in
            XCTAssertEqual(payload.id, "task")
            destination = display
        }
        XCTAssertTrue(
            controller.drop(in: .tasks, surface: "B", displayUUID: "B", validIDs: ["task"], pinnedOrderLocked: false) {
                _ in
                XCTAssertNil(StripBlockLanding.target(pointerX: 150, frames: [:]))
            }
        )
        XCTAssertEqual(destination, "B")
        XCTAssertNil(controller.draggingPayload)
    }

    func testCenteredBarMarginOnlyMovesLiveTasksFromAnotherSurface() {
        let controller = DragController()
        var destinations: [String] = []
        controller.onCrossStripDrop = { _, display in destinations.append(display) }
        _ = controller.begin(.init(area: .pinned, id: "pin", bundleID: "app", item: nil, surface: "A"))
        XCTAssertFalse(controller.dropOnDisplayMargin(surface: "B", displayUUID: "B", validIDs: ["pin"]))

        _ = controller.begin(.init(area: .tasks, id: "task", bundleID: "app", item: nil, surface: "A"))
        XCTAssertFalse(controller.dropOnDisplayMargin(surface: "A", displayUUID: "A", validIDs: ["task"]))
        XCTAssertFalse(controller.dropOnDisplayMargin(surface: "B", displayUUID: "B", validIDs: []))
        XCTAssertTrue(controller.dropOnDisplayMargin(surface: "B", displayUUID: "B", validIDs: ["task"]))
        XCTAssertFalse(controller.dropOnDisplayMargin(surface: "B", displayUUID: "B", validIDs: ["task"]))
        XCTAssertEqual(destinations, ["B"])
    }

    func testCombinedDragCanReorderLocallyWithoutMovingAnArbitraryWindowToAnotherDisplay() {
        let controller = DragController()
        let group = DragPayload(
            area: .tasks,
            id: "one",
            bundleID: "editor",
            item: nil,
            surface: "A",
            allowsDisplayMove: false
        )
        controller.onCrossStripDrop = { _, _ in XCTFail() }
        _ = controller.begin(group)
        XCTAssertTrue(
            controller.drop(in: .tasks, surface: "A", displayUUID: "A", validIDs: ["one"], pinnedOrderLocked: false) {
                XCTAssertEqual($0, "one")
            }
        )
        _ = controller.begin(group)
        XCTAssertFalse(controller.canDropTaskFromAnotherSurface(on: "B"))
        XCTAssertFalse(
            controller.drop(in: .tasks, surface: "B", displayUUID: "B", validIDs: ["one"], pinnedOrderLocked: false) {
                _ in XCTFail()
            }
        )
        XCTAssertNil(controller.draggingPayload)
    }

    func testSameDisplayDoesNotMoveWindowAndCancelledDragCannotReorder() {
        let controller = DragController()
        let task = DragPayload(area: .tasks, id: "task", bundleID: "app", item: nil, surface: "A")
        controller.onCrossStripDrop = { _, _ in XCTFail() }
        _ = controller.begin(task)
        XCTAssertTrue(
            controller.drop(in: .tasks, surface: "A", displayUUID: "A", validIDs: ["task"], pinnedOrderLocked: false) {
                XCTAssertEqual($0, "task")
            }
        )
        _ = controller.begin(task)
        XCTAssertFalse(
            controller.drop(in: .tasks, surface: "B", displayUUID: "B", validIDs: [], pinnedOrderLocked: false) { _ in
                XCTFail()
            }
        )
        controller.cancelDrag()
        XCTAssertFalse(
            controller.drop(in: .tasks, surface: "A", displayUUID: "A", validIDs: ["task"], pinnedOrderLocked: false) {
                _ in XCTFail()
            }
        )
    }
}
