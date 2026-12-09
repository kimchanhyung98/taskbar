import XCTest

@testable import Taskbar

/// 막대 밖 16pt 허용 영역과 항목 사이 간격에서도 x 좌표로 삽입 위치 결정.
final class StripBlockLandingTests: XCTestCase {
    /// 너비 40pt·간격 2pt인 항목 세 개. 중심 x 좌표는 20·62·104.
    private let live: [String: CGRect] = [
        "a": CGRect(x: 0, y: 0, width: 40, height: 54),
        "b": CGRect(x: 42, y: 0, width: 40, height: 54),
        "c": CGRect(x: 84, y: 0, width: 40, height: 54),
    ]

    private func hit(_ x: CGFloat, _ frames: [String: CGRect]? = nil) -> String {
        guard let t = StripBlockLanding.target(pointerX: x, frames: frames ?? live) else { return "nil" }
        return "\(t.id)\(t.after ? ">" : "<")"
    }

    func testLandsOnTheHalfThePointerIsIn() {
        XCTAssertEqual(hit(10), "a<")
        XCTAssertEqual(hit(30), "a>")
        XCTAssertEqual(hit(55), "b<")
        XCTAssertEqual(hit(70), "b>")
    }

    /// 항목 사이 2pt 간격과 영역 바깥에서도 가장 가까운 삽입 위치 반환.
    func testEveryPointerPositionResolvesToASlot() {
        for x in stride(from: CGFloat(-200), through: 400, by: 1) {
            XCTAssertNotEqual(hit(x), "nil", "x=\(x)에서 삽입 위치를 찾을 수 있어야 한다")
        }
    }

    /// 간격 양쪽의 판정이 왼쪽 항목 뒤·오른쪽 항목 앞인 같은 삽입 위치를 가리킴.
    func testTheGapResolvesToTheSameInsertionSlotFromEitherSide() {
        XCTAssertEqual(hit(40.9), "a>")
        XCTAssertEqual(hit(43.1), "b<")
    }

    /// 항목 영역 왼쪽에서는 첫 항목 앞에 삽입.
    func testFarLeftInsertsBeforeTheFirstCard() {
        XCTAssertEqual(hit(-500), "a<")
    }

    /// 항목 영역 오른쪽에서는 마지막 항목 뒤에 삽입.
    func testFarRightInsertsAfterTheLastCard() {
        XCTAssertEqual(hit(9999), "c>")
    }

    /// 막대 위 16pt 허용 영역에서도 삽입 가능하도록 y 좌표 영향 배제.
    func testVerticalPositionIsIrrelevantByConstruction() {
        // 세로 위치만 바꾼 프레임에도 동일한 x 좌표의 삽입 결과 유지.
        let shifted = live.mapValues { $0.offsetBy(dx: 0, dy: 500) }
        for x in stride(from: CGFloat(-50), through: 200, by: 7) {
            XCTAssertEqual(hit(x, shifted), hit(x), "세로 위치를 바꿔도 x=\(x)의 삽입 위치는 같아야 한다")
        }
    }

    /// 측정되지 않은 프레임은 원점 부근의 가짜 삽입 위치를 만들지 않음.
    func testUnmeasuredFramesAreIgnored() {
        XCTAssertEqual(hit(500, ["ghost": .zero]), "nil")
        XCTAssertEqual(hit(50, ["a": live["a"]!, "ghost": .zero]), "a>")
    }

    /// 삽입할 항목이 없으면 nil 반환.
    func testEmptyLiveZone() {
        XCTAssertEqual(hit(50, [:]), "nil")
    }

    /// 거리 동률이면 딕셔너리 순회 순서와 무관한 결과 유지.
    func testTiesAreResolvedDeterministically() {
        let symmetric: [String: CGRect] = [
            "z": CGRect(x: 0, y: 0, width: 40, height: 54),
            "a": CGRect(x: 60, y: 0, width: 40, height: 54),
        ]
        // x=50은 중심 20과 80에서 각각 30pt 거리.
        let first = hit(50, symmetric)
        XCTAssertEqual(first, "a<")
        for _ in 0..<50 { XCTAssertEqual(hit(50, symmetric), first) }
    }

    func testDifferentAppDropUsesWholeVisibleGroupBoundary() {
        let frames = [
            "a1": CGRect(x: 0, y: 0, width: 40, height: 40),
            "a2": CGRect(x: 40, y: 0, width: 40, height: 40),
            "b": CGRect(x: 80, y: 0, width: 40, height: 40),
        ]
        let keys = ["a1": "A", "a2": "A", "b": "B"]
        let before = StripBlockLanding.target(
            pointerX: 30,
            frames: frames,
            draggedID: "b",
            appKeyOf: keys,
            groupTasksByApp: true
        )
        let after = StripBlockLanding.target(
            pointerX: 50,
            frames: frames,
            draggedID: "b",
            appKeyOf: keys,
            groupTasksByApp: true
        )
        XCTAssertEqual(before?.id, "a1")
        XCTAssertEqual(before?.after, false)
        XCTAssertEqual(after?.id, "a2")
        XCTAssertEqual(after?.after, true)
    }

    func testSameAppDropAndUngroupedDropKeepIndividualWindowBoundary() {
        let frames = [
            "a1": CGRect(x: 0, y: 0, width: 40, height: 40),
            "a2": CGRect(x: 40, y: 0, width: 40, height: 40),
        ]
        let keys = ["a1": "A", "a2": "A", "b": "B"]
        let sameApp = StripBlockLanding.target(
            pointerX: 30,
            frames: frames,
            draggedID: "a2",
            appKeyOf: keys,
            groupTasksByApp: true
        )
        let ungrouped = StripBlockLanding.target(
            pointerX: 30,
            frames: frames,
            draggedID: "b",
            appKeyOf: keys,
            groupTasksByApp: false
        )
        XCTAssertEqual(sameApp?.id, "a1")
        XCTAssertEqual(sameApp?.after, true)
        XCTAssertEqual(ungrouped?.id, "a1")
        XCTAssertEqual(ungrouped?.after, true)
    }
}
