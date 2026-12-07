import XCTest

final class BarArrowCursorDecisionTests: XCTestCase {
    private func decision(
        frontmostWindowNumber: Int = 42,
        dockWindowNumber: Int? = 42,
        panelVisible: Bool = true,
        pointInContent: Bool = true,
        pressedMouseButtons: Int = 0,
        hasDraggingPayload: Bool = false,
        isSuspendedForPermissionLoss: Bool = false
    ) -> BarArrowCursorDecision {
        BarArrowCursorDecision.evaluate(
            frontmostWindowNumber: frontmostWindowNumber,
            dockWindowNumber: dockWindowNumber,
            panelVisible: panelVisible,
            pointInContent: pointInContent,
            pressedMouseButtons: pressedMouseButtons,
            hasDraggingPayload: hasDraggingPayload,
            isSuspendedForPermissionLoss: isSuspendedForPermissionLoss
        )
    }

    func testAllowsOnlyWhenAllConditionsAreMet() {
        XCTAssertEqual(decision(), .allow)
    }

    func testRejectsHiddenPanel() {
        XCTAssertEqual(decision(panelVisible: false), .panelHidden)
    }

    func testRejectsPointerOutsideOrCoveredByAnotherWindow() {
        XCTAssertEqual(decision(frontmostWindowNumber: 0), .differentWindow)
        XCTAssertEqual(decision(frontmostWindowNumber: 99), .differentWindow)
        XCTAssertEqual(decision(dockWindowNumber: nil), .differentWindow)
        XCTAssertEqual(decision(frontmostWindowNumber: 0, dockWindowNumber: 0), .differentWindow)
    }

    func testRejectsPointerOutsideBar() {
        XCTAssertEqual(decision(pointInContent: false), .outsideContent)
    }

    func testRejectsAnyPressedMouseButton() {
        for buttons in [1, 2, 4, 8, 3] {
            XCTAssertEqual(decision(pressedMouseButtons: buttons), .mouseButtonPressed)
        }
    }

    func testRejectsDraggingPayloadEvenWithoutPressedButton() {
        XCTAssertEqual(decision(hasDraggingPayload: true), .dragging)
    }

    func testRejectsPermissionSuspension() {
        XCTAssertEqual(decision(isSuspendedForPermissionLoss: true), .permissionSuspended)
    }

    func testBarArrowSwitchDefaultsOnAndCanBeDisabled() {
        XCTAssertEqual(DebugSwitch.barArrowCursor.kind, .killSwitch)
        XCTAssertTrue(DebugSwitch.barArrowCursor.isEnabled(in: [:]))
        XCTAssertFalse(DebugSwitch.barArrowCursor.isEnabled(in: [DebugSwitch.barArrowCursor.rawValue: "0"]))
    }
}
