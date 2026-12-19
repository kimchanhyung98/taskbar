import XCTest

final class WindowListMenuPlanTests: XCTestCase {
    private func record(
        _ id: String,
        bundle: String = "com.example.app",
        title: String = "창",
        status: WindowStatus = .inactive,
        groupID: String = ""
    ) -> WindowRecord {
        WindowRecord(
            id: WindowID(rawValue: id),
            appID: AppID(rawValue: "app:\(bundle)"),
            pid: 100,
            bundleIdentifier: bundle,
            title: title,
            bounds: nil,
            status: status,
            groupID: groupID
        )
    }

    private func snapshot(_ records: [WindowRecord]) -> DockSnapshot {
        DockSnapshot(
            windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
            orderedWindowIDs: records.map(\.id)
        )
    }

    func testFollowsSnapshotOrderAndExcludesOtherBundlesAndFallbackSeats() {
        let snap = snapshot([
            record("w1", title: "첫 번째 창"),
            record("x1", bundle: "com.other.app", title: "다른 앱"),
            record("app-com.example.app", title: "대체 항목"),
            record("w2", title: "두 번째 창", status: .active),
        ])
        let entries = WindowListMenuPlan.entries(snapshot: snap, bundleID: "com.example.app", fallbackTitle: "App")
        XCTAssertEqual(entries.map(\.title), ["첫 번째 창", "두 번째 창"])
        XCTAssertEqual(entries.map(\.actionWindowID), ["w1", "w2"])
        XCTAssertEqual(entries.map(\.marker), [.none, .front])
    }

    func testClosedPendingAndDisappearedAreExcluded() {
        let snap = snapshot([
            record("w1", status: .closedPending),
            record("w2", status: .disappeared),
            record("w3", title: "열린 창"),
        ])
        let entries = WindowListMenuPlan.entries(snapshot: snap, bundleID: "com.example.app", fallbackTitle: "App")
        XCTAssertEqual(entries.map(\.title), ["열린 창"])
    }

    func testTabGroupFoldsToOneEntryTitledByVisibleTab() {
        let snap = snapshot([
            record("t1", title: "백그라운드 탭", status: .minimized, groupID: "tabgrp-100-s1"),
            record("t2", title: "화면에 보이는 탭", status: .inactive, groupID: "tabgrp-100-s1"),
        ])
        let entries = WindowListMenuPlan.entries(snapshot: snap, bundleID: "com.example.app", fallbackTitle: "App")
        XCTAssertEqual(entries.count, 1, "같은 탭 그룹의 창은 한 줄에 표시해야 합니다.")
        XCTAssertEqual(entries[0].title, "화면에 보이는 탭")
        XCTAssertEqual(entries[0].actionWindowID, "t2")
        XCTAssertEqual(entries[0].marker, .none)
    }

    func testMinimizedMarkerOnlyWhenWholeGroupMinimized() {
        let snap = snapshot([
            record("m1", title: "최소화한 창", status: .minimized),
            record("h1", title: "숨긴 창", status: .hidden),
        ])
        let entries = WindowListMenuPlan.entries(snapshot: snap, bundleID: "com.example.app", fallbackTitle: "App")
        XCTAssertEqual(entries[0].marker, .minimized, "그룹 전체가 최소화되면 ◇ 표시가 필요합니다.")
        XCTAssertEqual(entries[1].marker, .none, "숨긴 창에는 최소화 표시 ◇가 없어야 합니다.")
    }

    func testBlankTitleFallsBackToAppName() {
        let snap = snapshot([record("w1", title: "  ")])
        let entries = WindowListMenuPlan.entries(snapshot: snap, bundleID: "com.example.app", fallbackTitle: "내 앱")
        XCTAssertEqual(entries[0].title, "내 앱")
    }

    func testPreferredWindowIgnoresAppFallbackButIncludesHiddenAndMinimizedWindowsOfTargetProcess() {
        let bundle = "com.example.app"
        let fallback = record("app-com.example.app")
        XCTAssertNil(WindowListMenuPlan.preferredWindow(snapshot: snapshot([fallback]), bundleID: bundle, pid: 100))
        for status in [WindowStatus.hidden, .minimized] {
            let snap = snapshot([fallback, record("w1", status: status)])
            XCTAssertEqual(WindowListMenuPlan.preferredWindow(snapshot: snap, bundleID: bundle, pid: 100), "w1")
            XCTAssertNil(WindowListMenuPlan.preferredWindow(snapshot: snap, bundleID: bundle, pid: 101))
        }
    }

    func testEmptyForBundleWithNoRealWindows() {
        let snap = snapshot([record("app-com.example.app", title: "대체 항목")])
        XCTAssertTrue(
            WindowListMenuPlan.entries(snapshot: snap, bundleID: "com.example.app", fallbackTitle: "App").isEmpty
        )
    }
}
