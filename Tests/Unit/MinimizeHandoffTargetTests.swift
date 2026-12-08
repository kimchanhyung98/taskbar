import XCTest

@testable import Taskbar

final class MinimizeHandoffTargetTests: XCTestCase {
    private func record(_ id: String, pid: Int32, wid: CGWindowID?, status: WindowStatus = .inactive) -> WindowRecord {
        var r = WindowRecord(
            id: WindowID(rawValue: id),
            appID: AppID(rawValue: "app-\(pid)"),
            pid: pid,
            bundleIdentifier: nil,
            title: "T",
            bounds: nil,
            status: status
        )
        r.cgWindowID = wid
        return r
    }

    private func snapshot(_ records: [WindowRecord]) -> DockSnapshot {
        DockSnapshot(
            windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
            orderedWindowIDs: records.map(\.id)
        )
    }

    private func z(_ pairs: [(Int32, CGWindowID)]) -> [MinimizeHandoffTarget.ZOrderedWindow] {
        pairs.map { .init(pid: $0.0, cgWindowID: $0.1) }
    }

    /// B1 > A > B2 순서에서는 바로 아래의 다른 앱 A와 해당 창으로 포커스 인계.
    func testOtherAppDirectlyBeneathIsSwitchedTo() {
        let b1 = record("b1", pid: 2, wid: 21, status: .active)
        let a = record("a", pid: 1, wid: 11)
        let b2 = record("b2", pid: 2, wid: 22)
        let verdict = MinimizeHandoffTarget.select(
            zOrder: z([(2, 21), (1, 11), (2, 22)]),
            target: b1,
            snapshot: snapshot([b1, a, b2])
        )
        XCTAssertEqual(verdict, .switchTo(pid: 1, cgWindowID: 11, windowID: WindowID(rawValue: "a")))
    }

    /// B1 > B2 > A 순서에서는 같은 앱의 B2를 AppKit이 활성화하도록 명시적 인계 생략.
    func testSiblingDirectlyBeneathTakesOver() {
        let b1 = record("b1", pid: 2, wid: 21, status: .active)
        let b2 = record("b2", pid: 2, wid: 22)
        let a = record("a", pid: 1, wid: 11)
        let verdict = MinimizeHandoffTarget.select(
            zOrder: z([(2, 21), (2, 22), (1, 11)]),
            target: b1,
            snapshot: snapshot([b1, b2, a])
        )
        XCTAssertEqual(verdict, .siblingTakesOver(windowID: WindowID(rawValue: "b2")))
    }

    /// 중간에 있는 미추적 창은 건너뛰고 스냅샷의 다음 창 선택.
    func testUnadmittedWindowsAreSkipped() {
        let b1 = record("b1", pid: 2, wid: 21, status: .active)
        let a = record("a", pid: 1, wid: 11)
        let verdict = MinimizeHandoffTarget.select(
            zOrder: z([(2, 21), (9, 99), (1, 11)]),
            target: b1,
            snapshot: snapshot([b1, a])
        )
        XCTAssertEqual(verdict, .switchTo(pid: 1, cgWindowID: 11, windowID: WindowID(rawValue: "a")))
    }

    /// 최소화 대상보다 위에 있는 창은 인계 후보에서 제외.
    func testEntriesAboveTargetAreIgnored() {
        let b1 = record("b1", pid: 2, wid: 21, status: .active)
        let c = record("c", pid: 3, wid: 31)
        let a = record("a", pid: 1, wid: 11)
        let verdict = MinimizeHandoffTarget.select(
            zOrder: z([(3, 31), (2, 21), (1, 11)]),
            target: b1,
            snapshot: snapshot([b1, c, a])
        )
        XCTAssertEqual(verdict, .switchTo(pid: 1, cgWindowID: 11, windowID: WindowID(rawValue: "a")))
    }

    /// CG 창 번호가 없어 대상 위치를 찾지 못하면 최상단부터 검색.
    func testTargetMissingFromZOrderScansFromTop() {
        let b1 = record("b1", pid: 2, wid: nil, status: .active)
        let a = record("a", pid: 1, wid: 11)
        let verdict = MinimizeHandoffTarget.select(
            zOrder: z([(1, 11)]),
            target: b1,
            snapshot: snapshot([b1, a])
        )
        XCTAssertEqual(verdict, .switchTo(pid: 1, cgWindowID: 11, windowID: WindowID(rawValue: "a")))
    }

    /// 인계할 화면 위 창이 없으면 none 반환. 대체 경로는 호출자가 결정.
    func testNoCandidateYieldsNone() {
        let b1 = record("b1", pid: 2, wid: 21, status: .active)
        let hidden = record("h", pid: 1, wid: 11, status: .hidden)
        let verdict = MinimizeHandoffTarget.select(
            zOrder: z([(2, 21), (1, 11)]),
            target: b1,
            snapshot: snapshot([b1, hidden])
        )
        XCTAssertEqual(verdict, .none)
        XCTAssertEqual(MinimizeHandoffTarget.select(zOrder: [], target: b1, snapshot: snapshot([b1])), .none)
    }
}
