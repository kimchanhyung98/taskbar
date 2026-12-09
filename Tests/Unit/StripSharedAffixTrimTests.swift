import XCTest

final class StripSharedAffixTrimTests: XCTestCase {
    func testSharedProfilePrefixIsRemoved() {
        XCTAssertEqual(
            StripSharedAffixTrim.trimmingSharedAffixes(["개인 — 시작 페이지", "개인 — 동영상"]),
            ["시작 페이지", "동영상"]
        )
    }

    /// 공통 접두사 "mio: N"을 콜론 경계까지만 제거해 "otifications"/"ew Tab" 같은 단어 훼손 방지.
    func testPrefixIsCutBackToASeparatorBoundary() {
        XCTAssertEqual(
            StripSharedAffixTrim.trimmingSharedAffixes(["mio: Notifications", "mio: New Tab"]),
            ["Notifications", "New Tab"]
        )
    }

    func testSharedSuffixIsRemoved() {
        XCTAssertEqual(
            StripSharedAffixTrim.trimmingSharedAffixes(["문서 - Pages", "이력서 - Pages"]),
            ["문서", "이력서"]
        )
    }

    /// 다른 프로필이 섞이면 접두사가 창 구분에 필요하므로 그룹 전체의 원문 유지.
    func testAPrefixThatNoLongerMatchesEveryCardIsKept() {
        let titles = ["개인 — 시작 페이지", "개인 — 동영상", "업무 — 문서"]
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes(titles), titles)
    }

    func testIdenticalTitlesAreKept() {
        let titles = ["New Tab", "New Tab"]
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes(titles), titles)
    }

    /// 하나라도 빈 제목이 되면 일부만 자르지 않고 그룹 전체의 원문 유지.
    func testGroupIsKeptWhenAnyTitleWouldBecomeEmpty() {
        let titles = ["개인 — 시작 페이지", "개인 — "]
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes(titles), titles)
    }

    func testSingleTitleIsUntouched() {
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes(["개인 — 시작 페이지"]), ["개인 — 시작 페이지"])
    }

    /// 공통 접두사가 구분자 경계로 끝나지 않으면 원문 유지.
    func testUnstructuredSharedPrefixIsKept() {
        let titles = ["Report 2026 A", "Report 2026 B"]
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes(titles), titles)
    }

    func testTitlesWithNothingInCommonAreUntouched() {
        let titles = ["시작 페이지", "동영상"]
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes(titles), titles)
    }

    func testEmptyInputIsUntouched() {
        XCTAssertEqual(StripSharedAffixTrim.trimmingSharedAffixes([]), [])
    }

    func testPrefixAndSuffixCanBothGo() {
        XCTAssertEqual(
            StripSharedAffixTrim.trimmingSharedAffixes(["개인 — 시작 페이지 - Safari", "개인 — 동영상 - Safari"]),
            ["시작 페이지", "동영상"]
        )
    }
}
