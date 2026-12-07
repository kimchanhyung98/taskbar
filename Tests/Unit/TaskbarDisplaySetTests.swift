import XCTest

final class TaskbarDisplaySetTests: XCTestCase {
    func testSpaceSwitchOnADisplayWithoutATaskbarOnlyFallsBackForSharedSpaces() {
        func target(_ uuid: String, separate: Bool, pointer: String?) -> String? {
            TaskbarDisplaySet.spaceSwitchTarget(
                for: uuid,
                units: ["A", "B"],
                separateSpaces: separate,
                unitDisplayUUID: { $0 },
                pointerUnit: pointer
            )
        }
        XCTAssertEqual(target("B", separate: true, pointer: "A"), "B")
        XCTAssertNil(target("C", separate: true, pointer: "B"))
        XCTAssertEqual(target("B", separate: false, pointer: "A"), "B")
        XCTAssertEqual(target("C", separate: false, pointer: "B"), "B")
        XCTAssertEqual(target("C", separate: false, pointer: nil), "A")
    }

    func testDiffKeepsCurrentOrderForAddedAndKept() {
        let diff = TaskbarDisplaySet.diff(previous: ["A", "B", "C"], current: ["C", "D", "A"])
        XCTAssertEqual(diff.added, ["D"])
        XCTAssertEqual(diff.removed, ["B"])
        XCTAssertEqual(diff.kept, ["C", "A"])
    }

    func testDiffEmptyToSomething() {
        let diff = TaskbarDisplaySet.diff(previous: [], current: ["A"])
        XCTAssertEqual(diff, TaskbarDisplaySet.Diff(added: ["A"], removed: [], kept: []))
    }

    func testDesiredUnitKeysSingleUnitForFollowMouseMainDisplayAndPinned() {
        XCTAssertEqual(
            TaskbarDisplaySet.desiredUnitKeys(
                placement: .followMouse,
                connectedKeys: ["A", "B"],
                physicalDisplayCount: 2
            ),
            [nil]
        )
        XCTAssertEqual(
            TaskbarDisplaySet.desiredUnitKeys(
                placement: .mainDisplay,
                connectedKeys: ["A", "B"],
                physicalDisplayCount: 2
            ),
            [nil]
        )
        let pinned = TaskbarScreenPlacement.pinned(PinnedScreenSelection(uuid: "B", name: "LG"))
        XCTAssertEqual(
            TaskbarDisplaySet.desiredUnitKeys(placement: pinned, connectedKeys: ["A", "B"], physicalDisplayCount: 2),
            [nil]
        )
    }

    func testDesiredUnitKeysOnePerDisplayForAllScreensModes() {
        XCTAssertEqual(
            TaskbarDisplaySet.desiredUnitKeys(
                placement: .allScreens,
                connectedKeys: ["A", "B"],
                physicalDisplayCount: 2
            ),
            ["A", "B"]
        )
        XCTAssertEqual(
            TaskbarDisplaySet.desiredUnitKeys(
                placement: .allScreens,
                connectedKeys: ["B"],
                physicalDisplayCount: 1
            ),
            ["B"]
        )
    }

    func testHeadlessStartupAndReconnectUsePhysicalScreenCountInEveryMode() {
        let modes: [TaskbarScreenPlacement] = [
            .followMouse, .pinned(.init(uuid: "A", name: "A")), .allScreens, .mainDisplay,
        ]
        for mode in modes {
            XCTAssertEqual(
                TaskbarDisplaySet.desiredUnitKeys(placement: mode, connectedKeys: [], physicalDisplayCount: 0),
                []
            )
            XCTAssertEqual(
                TaskbarDisplaySet.desiredUnitKeys(placement: mode, connectedKeys: [], physicalDisplayCount: 1),
                [nil]
            )
            XCTAssertEqual(
                TaskbarDisplaySet.desiredUnitKeys(placement: mode, connectedKeys: ["A"], physicalDisplayCount: 1),
                mode.showsOnEveryDisplay ? ["A"] : [nil]
            )
        }
    }
}
