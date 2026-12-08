import XCTest

@testable import Taskbar

final class FrontWindowIndicatorDecisionTests: XCTestCase {
    private func item(_ id: String, status: WindowStatus, groupID: String = "") -> StripItem {
        StripItem(
            record: WindowRecord(
                id: WindowID(rawValue: id),
                appID: AppID(rawValue: "app:com.example"),
                pid: 100,
                bundleIdentifier: "com.example",
                title: id,
                bounds: nil,
                status: status,
                groupID: groupID
            )
        )
    }

    private func decide(
        _ items: [StripItem],
        optimistic: [String: OptimisticWindowState] = [:]
    ) -> Set<String> {
        FrontWindowIndicatorDecision.frontWindowChipIDs(items: items, optimisticStates: optimistic)
    }

    func testOnlyTheFocusedWindowOfTheFrontmostAppWidens() {
        let items = [item("a", status: .active), item("b", status: .inactive), item("c", status: .minimized)]
        XCTAssertEqual(decide(items), ["a"])
    }

    func testNothingWidensWhenNoWindowIsFocused() {
        XCTAssertEqual(decide([item("a", status: .inactive), item("b", status: .hidden)]), [])
    }

    func testAppLevelFallbackChipNeverWidens() {
        // app-* 항목에 active가 들어와도 실제 창의 활성 표시 대상으로 사용하지 않음.
        let fallback = item("app-com.example", status: .active, groupID: "app-com.example")
        XCTAssertTrue(fallback.isAppLevelFallback)
        XCTAssertEqual(decide([fallback]), [])
    }

    func testClickedWindowWinsOverSnapshotBeforeTheNextRound() {
        let items = [item("a", status: .active), item("b", status: .inactive)]
        let optimistic = ["b": OptimisticWindowState(status: .active, createdAt: Date())]
        XCTAssertEqual(decide(items, optimistic: optimistic), ["b"])
    }

    func testNewestPredictionWinsWhenTwoAreInFlight() {
        let items = [item("a", status: .inactive), item("b", status: .inactive)]
        let older = OptimisticWindowState(status: .active, createdAt: Date(timeIntervalSinceNow: -1))
        let newer = OptimisticWindowState(status: .active, createdAt: Date())
        XCTAssertEqual(decide(items, optimistic: ["a": older, "b": newer]), ["b"])
    }

    func testMinimizingTheFrontWindowDropsItsBarImmediately() {
        let items = [item("a", status: .active), item("b", status: .inactive)]
        let folding = ["a": OptimisticWindowState(status: .minimized, createdAt: Date())]
        XCTAssertEqual(decide(items, optimistic: folding), [])
        // 시스템이 예측한 다음 전경 창으로 활성 표시 이동.
        let handoff = [
            "a": OptimisticWindowState(status: .minimized, createdAt: Date()),
            "b": OptimisticWindowState(
                status: .active,
                createdAt: Date(),
                focusHandoffGrace: true,
                systemPredicted: true
            ),
        ]
        XCTAssertEqual(decide(items, optimistic: handoff), ["b"])
    }
}
