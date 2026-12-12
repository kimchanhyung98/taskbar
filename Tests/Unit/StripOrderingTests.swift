import XCTest

final class StripOrderingTests: XCTestCase {
    /// 스냅샷을 갱신해도 사용자가 정한 순서를 유지.
    func testReconcileKeepsManualOrderOnUnchangedRefresh() {
        let manual = ["C", "A", "B"]
        let result = StripOrdering.reconcile(remembered: manual, current: ["A", "B", "C"])
        XCTAssertEqual(result, ["C", "A", "B"])
    }

    /// 새 창은 기존 순서 뒤에 추가.
    func testReconcileAppendsNewcomersAtTail() {
        let result = StripOrdering.reconcile(remembered: ["C", "A", "B"], current: ["A", "B", "C", "D"])
        XCTAssertEqual(result, ["C", "A", "B", "D"])
    }

    /// 새 창이 여러 개면 스냅샷 안에서의 상대 순서를 유지.
    func testReconcileAppendsMultipleNewcomersInCurrentOrder() {
        let result = StripOrdering.reconcile(remembered: ["B", "A"], current: ["A", "B", "D", "C"])
        XCTAssertEqual(result, ["B", "A", "D", "C"])
    }

    /// 분리한 탭으로 새 창이 생기면 수동으로 옮긴 기존 앱 작업 옆에 배치.
    func testReconcileInsertsNewWindowNextToSameAppSibling() {
        let appKeyOf = ["A": "a", "G": "ghostty", "B": "b", "G2": "ghostty"]
        let result = StripOrdering.reconcile(
            remembered: ["A", "G", "B"],
            current: ["A", "G", "G2", "B"],
            appKeyOf: appKeyOf
        )
        XCTAssertEqual(result, ["A", "G", "G2", "B"])
    }

    /// 같은 앱의 기존 작업이 없으면 맨 뒤에 추가.
    func testReconcileAppendsBrandNewAppAtTail() {
        let appKeyOf = ["A": "a", "G": "ghostty", "B": "b", "X": "x"]
        let result = StripOrdering.reconcile(
            remembered: ["G", "A", "B"],
            current: ["A", "G", "B", "X"],
            appKeyOf: appKeyOf
        )
        XCTAssertEqual(result, ["G", "A", "B", "X"])
    }

    /// 닫힌 작업이 빠져도 나머지 순서를 유지.
    func testReconcileDropsClosedAndPreservesRest() {
        let result = StripOrdering.reconcile(remembered: ["C", "A", "B", "D"], current: ["B", "C", "D"])
        XCTAssertEqual(result, ["C", "B", "D"])
    }

    /// 사용자가 떨어뜨려 배치한 같은 앱의 작업은 자동으로 다시 묶지 않음.
    func testReconcileDoesNotRegroupScatteredSameAppChips() {
        let scattered = ["A1", "B", "A2"]
        let result = StripOrdering.reconcile(remembered: scattered, current: ["A1", "A2", "B"])
        XCTAssertEqual(result, ["A1", "B", "A2"])
    }

    /// 창이 동시에 열리고 닫혀도 살아 있는 작업들의 상대 순서를 유지.
    func testReconcileHandlesSimultaneousCloseAndOpen() {
        let result = StripOrdering.reconcile(remembered: ["C", "A", "B"], current: ["C", "B", "E"])
        XCTAssertEqual(result, ["C", "B", "E"])
    }

    /// 저장 순서가 없으면 현재 스냅샷 순서를 따름.
    func testReconcileWithEmptyMemoryAdoptsCurrentOrder() {
        let result = StripOrdering.reconcile(remembered: [], current: ["A", "B", "C"])
        XCTAssertEqual(result, ["A", "B", "C"])
    }

    /// 오른쪽 절반에 놓으면 대상 뒤로 이동.
    func testReorderingDropsAfterTarget() {
        let result = StripOrdering.reordering(["A", "B", "C"], move: "A", relativeTo: "C", after: true)
        XCTAssertEqual(result, ["B", "C", "A"])
    }

    /// 왼쪽 절반에 놓으면 대상 앞으로 이동.
    func testReorderingDropsBeforeTarget() {
        let result = StripOrdering.reordering(["A", "B", "C"], move: "A", relativeTo: "C", after: false)
        XCTAssertEqual(result, ["B", "A", "C"])
    }

    /// 앞쪽 항목으로 드래그해도 같은 삽입 규칙을 적용.
    func testReorderingMovesLeftBeforeTarget() {
        let result = StripOrdering.reordering(["A", "B", "C"], move: "C", relativeTo: "A", after: false)
        XCTAssertEqual(result, ["C", "A", "B"])
    }

    /// 자기 자신이나 사라진 항목은 순서 변경 대상에서 제외.
    func testReorderingGuardsSelfAndMissing() {
        XCTAssertEqual(StripOrdering.reordering(["A", "B"], move: "A", relativeTo: "A", after: true), ["A", "B"])
        XCTAssertEqual(StripOrdering.reordering(["A", "B"], move: "Z", relativeTo: "A", after: true), ["A", "B"])
        XCTAssertEqual(StripOrdering.reordering(["A", "B"], move: "A", relativeTo: "Z", after: false), ["A", "B"])
    }

    /// 창 없는 작업의 앱 ID도 재실행 후 복원. 임시 CG 창 식별자는 제외.
    func testPersistableLiveOrderKeepsOnlyWindowChips() {
        let order = ["tabgrp-1-s1", "app-com.x", "cgw-legacy", "tabgrp-2-s1", "app-com.y"]
        XCTAssertEqual(
            StripOrdering.persistableLiveOrder(order),
            ["tabgrp-1-s1", "app-com.x", "tabgrp-2-s1", "app-com.y"]
        )
    }

    /// 창 없는 작업이 실제 창으로 바뀔 때 그 자리를 인계.
    func testSubstitutingInheritsRankOnUpgrade() {
        let result = StripOrdering.substituting(["C", "app-com.x", "B"], oldID: "app-com.x", newID: "cgw-42")
        XCTAssertEqual(result, ["C", "cgw-42", "B"])
    }

    /// 저장 순서에 없는 ID나 이미 등록된 ID로 교체할 때는 중복 생성을 방지.
    func testSubstitutingIsGuardedAgainstMissingOrDuplicate() {
        XCTAssertEqual(StripOrdering.substituting(["A", "B"], oldID: "Z", newID: "cgw-42"), ["A", "B"])
        XCTAssertEqual(StripOrdering.substituting(["A", "B"], oldID: "A", newID: "B"), ["A", "B"])
    }
}
