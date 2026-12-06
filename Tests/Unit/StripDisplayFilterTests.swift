import XCTest

final class StripDisplayFilterTests: XCTestCase {
    private let onA = StripDisplayFilter(scope: "A", connectedUUIDs: ["A", "B"], primaryUUID: "A")
    private let onB = StripDisplayFilter(scope: "B", connectedUUIDs: ["A", "B"], primaryUUID: "A")

    func testMainAndOwningScopeMirrorsOnPrimaryAndFiltersOtherBars() {
        let ids: Set<String> = ["A", "B", "C"]
        func filter(_ bar: String?, primary: String?, scope: TaskbarDisplayButtonScope) -> StripDisplayFilter {
            .forTaskbar(on: bar, buttonScope: scope, connectedUUIDs: ids, primaryUUID: primary)
        }
        XCTAssertEqual(filter("B", primary: "B", scope: .mainAndOwningDisplay), .unfiltered)
        XCTAssertEqual(filter("A", primary: nil, scope: .mainAndOwningDisplay), .unfiltered)
        XCTAssertEqual(filter(nil, primary: "A", scope: .owningDisplay), .unfiltered)
        for bar in ids {
            XCTAssertEqual(filter(bar, primary: "A", scope: .allDisplays), .unfiltered)
            let own = filter(bar, primary: "A", scope: .owningDisplay)
            let hybrid = filter(bar, primary: "A", scope: .mainAndOwningDisplay)
            for owner in ids {
                XCTAssertEqual(own.shows(.window(displayUUID: owner)), bar == owner)
                XCTAssertEqual(hybrid.shows(.window(displayUUID: owner)), bar == "A" || bar == owner)
                XCTAssertEqual(hybrid.shows(.runningWithoutWindow(displayUUID: owner)), bar == "A" || bar == owner)
            }
            XCTAssertTrue(hybrid.shows(.launcher))
        }
    }

    func testLaunchersShowEverywhere() {
        XCTAssertTrue(onA.shows(.launcher))
        XCTAssertTrue(onB.shows(.launcher))
        XCTAssertTrue(StripDisplayFilter.unfiltered.shows(.launcher))
    }

    func testNilScopeShowsEverything() {
        let filter = StripDisplayFilter(scope: nil, connectedUUIDs: ["A", "B"], primaryUUID: "A")
        XCTAssertTrue(filter.shows(.window(displayUUID: "B")))
        XCTAssertTrue(filter.shows(.window(displayUUID: nil)))
        XCTAssertTrue(filter.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertTrue(StripDisplayFilter.unfiltered.shows(.window(displayUUID: "Z")))
    }

    func testWindowShowsOnlyOnItsOwnDisplay() {
        XCTAssertTrue(onA.shows(.window(displayUUID: "A")))
        XCTAssertFalse(onB.shows(.window(displayUUID: "A")))
        XCTAssertTrue(onB.shows(.window(displayUUID: "B")))
        XCTAssertFalse(onA.shows(.window(displayUUID: "B")))
    }

    /// 실행 중이지만 창이 없으면 마지막 화면에만 표시하고, 위치가 없으면 주 화면에 표시.
    func testRunningWithoutWindowShowsOnItsHomeElsePrimary() {
        XCTAssertTrue(onA.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertFalse(onB.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertFalse(onA.shows(.runningWithoutWindow(displayUUID: "B")))
        XCTAssertTrue(onB.shows(.runningWithoutWindow(displayUUID: "B")))
        XCTAssertTrue(onA.shows(.runningWithoutWindow(displayUUID: "GONE")))
    }

    /// 창 위치를 알 수 없으면 메뉴 막대가 있는 주 화면에만 표시.
    func testUnknownDisplayFallsToPrimary() {
        XCTAssertTrue(onA.shows(.window(displayUUID: nil)))
        XCTAssertFalse(onB.shows(.window(displayUUID: nil)))
    }

    /// 연결이 끊긴 화면에 속한 창도 주 화면에 표시.
    func testDisconnectedDisplayFallsToPrimary() {
        XCTAssertTrue(onA.shows(.window(displayUUID: "GONE")))
        XCTAssertFalse(onB.shows(.window(displayUUID: "GONE")))
    }

    func testUnidentifiedPrimaryShowsUnknownItemsOnOneConnectedDisplay() {
        let connected: Set<String> = ["C", "B"]
        let onB = StripDisplayFilter(scope: "B", connectedUUIDs: connected, primaryUUID: nil)
        let onC = StripDisplayFilter(scope: "C", connectedUUIDs: connected, primaryUUID: nil)
        let unknownItems: [StripDisplayFilter.Subject] = [
            .window(displayUUID: nil), .window(displayUUID: "GONE"),
            .runningWithoutWindow(displayUUID: nil), .runningWithoutWindow(displayUUID: "GONE"),
        ]
        for item in unknownItems {
            XCTAssertTrue(onB.shows(item))
            XCTAssertFalse(onC.shows(item))
        }
        XCTAssertFalse(onB.shows(.window(displayUUID: "C")))
        XCTAssertTrue(onC.shows(.window(displayUUID: "C")))
    }

    func testEmptyDisplayTableHidesUnknownItemsOnAScopedStrip() {
        let filter = StripDisplayFilter(scope: "A", connectedUUIDs: [], primaryUUID: nil)
        XCTAssertFalse(filter.shows(.window(displayUUID: nil)))
        XCTAssertFalse(filter.shows(.window(displayUUID: "A")))
        XCTAssertFalse(filter.shows(.runningWithoutWindow(displayUUID: nil)))
        XCTAssertTrue(filter.shows(.launcher))
    }
}
