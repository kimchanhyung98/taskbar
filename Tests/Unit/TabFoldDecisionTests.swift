import CoreGraphics
import XCTest

/// 최소화한 백그라운드 탭의 중복 항목 방지 검증.
/// 멤버십·그림자 탭·프레임 일치·크기 일치 순으로 판정.
/// 그림자 탭은 직전 CG에는 있지만 AX에는 없던 ID로, 앱 재시작 뒤에도 재구성 가능.
final class TabFoldDecisionTests: XCTestCase {

    // AppTracker.frameKey와 같은 좌표 반올림 규칙으로 비교 키 생성.
    private func fk(_ b: CGRect?) -> String? {
        guard let b else { return nil }
        return
            "\(Int(b.origin.x.rounded())):\(Int(b.origin.y.rounded())):\(Int(b.size.width.rounded())):\(Int(b.size.height.rounded()))"
    }

    private func seat(
        cg: CGWindowID,
        bounds: CGRect?,
        min: Bool = true,
        former: Set<CGWindowID> = []
    ) -> TabFoldDecision.PlacedSeat {
        TabFoldDecision.PlacedSeat(activeCgID: cg, bounds: bounds, isMinimized: min, formerCgIDs: former)
    }

    private func verdict(
        cg: CGWindowID,
        bounds: CGRect?,
        min: Bool = true,
        onScreen: Bool? = false,
        shadow: Bool = false,
        placed: [TabFoldDecision.PlacedSeat]
    ) -> TabFoldDecision.Verdict {
        TabFoldDecision.verdict(
            candidateCgID: cg,
            candidateBounds: bounds,
            candidateIsMinimized: min,
            candidateIsOnScreen: onScreen,
            candidateIsKnownShadow: shadow,
            placedSeats: placed,
            frameKey: fk
        )
    }

    private let frame = CGRect(x: 172, y: 87, width: 1191, height: 831)

    // MARK: - 창 위치와 크기로 탭 그룹 판정

    func testSameFrameBackgroundTabFolds() {
        // 움직이지 않은 탭은 대표 항목과 프레임이 같으므로 정확 일치로 병합.
        let v = verdict(cg: 240522, bounds: frame, placed: [seat(cg: 249469, bounds: frame)])
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .exactFrame))
    }

    func testMovedWindowFoldsBySizeFallback() {
        // 이동 후 좌표만 오래된 탭은 동일 크기로 병합.
        let moved = frame.offsetBy(dx: 300, dy: -60)
        let v = verdict(cg: 240522, bounds: frame, placed: [seat(cg: 249469, bounds: moved)])
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .sameSize))
    }

    func testNonMinimizedOverlappingWindowGetsNewSeat() {
        // 최소화하지 않은 두 창의 중첩은 합법적인 별도 창으로 처리.
        let v = verdict(
            cg: 240522,
            bounds: frame,
            min: false,
            onScreen: true,
            placed: [seat(cg: 249469, bounds: frame, min: false)]
        )
        XCTAssertEqual(v, .newSeat)
    }

    func testOnScreenCandidateDoesNotSizeMatch() {
        // 화면에 보이는 후보는 크기가 같아도 백그라운드 탭으로 병합하지 않음.
        let moved = frame.offsetBy(dx: 300, dy: 0)
        let v = verdict(
            cg: 240522,
            bounds: frame,
            onScreen: true,
            placed: [seat(cg: 249469, bounds: moved)]
        )
        XCTAssertEqual(v, .newSeat)
    }

    func testUnknownVisibilityDoesNotFoldMinimizedWindowsBySizeAlone() {
        let moved = frame.offsetBy(dx: 300, dy: 0)
        let candidate = verdict(cg: 240522, bounds: frame, onScreen: nil, placed: [seat(cg: 249469, bounds: moved)])
        XCTAssertEqual(candidate, .newSeat)
    }

    // MARK: - 창 크기 변경 후 탭 그룹 소속 판정

    func testResizedWindowSplitsWithoutMembership() {
        // 좌표와 크기가 모두 오래되고 멤버십·그림자 이력이 없으면 새 항목 생성.
        let resized = CGRect(x: 172, y: 87, width: 900, height: 600)
        let v = verdict(cg: 240522, bounds: frame, placed: [seat(cg: 249469, bounds: resized)])
        XCTAssertEqual(v, .newSeat)
    }

    func testResizedWindowFoldsByMembership() {
        // 이전에 대표 탭이었던 후보는 오래된 좌표·크기와 무관하게 멤버십으로 병합.
        let resized = CGRect(x: 172, y: 87, width: 900, height: 600)
        let v = verdict(
            cg: 240522,
            bounds: frame,
            placed: [seat(cg: 249469, bounds: resized, former: [240522])]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .membership))
    }

    // MARK: - 최소화 상태 반영 지연 시 탭 그룹 판정

    func testMinLagRaceFoldsByMembership() {
        // 대표 창의 최소화 상태가 늦게 반영되어도 탭 멤버십이 있으면 병합.
        let moved = frame.offsetBy(dx: 300, dy: -60)
        let v = verdict(
            cg: 240522,
            bounds: frame,
            placed: [seat(cg: 249469, bounds: moved, min: false, former: [240522])]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .membership))
    }

    func testMinLagRaceWithoutMembershipStillSplits() {
        // 멤버십·그림자 이력이 없고 대표 창의 최소화도 미확정이면 별도 창으로 유지.
        let moved = frame.offsetBy(dx: 300, dy: -60)
        let v = verdict(
            cg: 240522,
            bounds: frame,
            placed: [seat(cg: 249469, bounds: moved, min: false)]
        )
        XCTAssertEqual(v, .newSeat)
    }

    // MARK: - 재시작 후 그림자 탭 후보의 그룹 판정

    func testShadowPoolFoldsDespiteStaleGeometryAndMinLag() {
        // 재시작 후 멤버십·기하 정보가 불충분하고 최소화 상태가 늦어도 그림자 이력으로 병합.
        // 대표 항목이 하나이므로 소유 관계도 학습.
        let resized = CGRect(x: 500, y: 300, width: 900, height: 600)
        let v = verdict(
            cg: 240522,
            bounds: frame,
            shadow: true,
            placed: [seat(cg: 249469, bounds: resized, min: false)]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .shadowPool))
    }

    func testShadowPoolRequiresMinimizedCandidate() {
        // 그림자 탭을 끌어내어 보이는 창으로 만들면 별도 항목 생성.
        let v = verdict(
            cg: 240522,
            bounds: frame.offsetBy(dx: 400, dy: 0),
            min: false,
            onScreen: true,
            shadow: true,
            placed: [seat(cg: 249469, bounds: frame, min: false)]
        )
        XCTAssertEqual(v, .newSeat)
    }

    func testShadowPoolWithNoPlacedSeatsCreatesSeat() {
        // 대표 항목이 없으면 최소화된 창 묶음의 첫 항목 생성.
        let v = verdict(cg: 240522, bounds: frame, shadow: true, placed: [])
        XCTAssertEqual(v, .newSeat)
    }

    func testShadowPoolMultiSeatFoldsWithoutLearning() {
        // 대표 항목이 여러 개이면 중복은 병합하되 불명확한 소유 관계는 학습하지 않음.
        let v = verdict(
            cg: 240522,
            bounds: CGRect(x: 1, y: 2, width: 300, height: 200),
            shadow: true,
            placed: [
                seat(cg: 249469, bounds: frame),
                seat(cg: 253982, bounds: frame.offsetBy(dx: 40, dy: 40)),
            ]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: nil, reason: .shadowPool))
    }

    func testMembershipWinsOverShadowPool() {
        // 멤버십이 있으면 여러 후보 중 정확한 소유자를 선택하므로 그림자 이력보다 우선.
        let v = verdict(
            cg: 240522,
            bounds: frame,
            shadow: true,
            placed: [
                seat(cg: 249469, bounds: frame.offsetBy(dx: 500, dy: 0), former: [240522]),
                seat(cg: 253982, bounds: frame),
            ]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .membership))
    }

    func testRealMinimizedWindowNotInShadowPoolGetsSeat() {
        // 처음부터 AX에 있는 독립 최소화 창은 그림자 탭이 아니므로 별도 항목 생성.
        let v = verdict(
            cg: 240522,
            bounds: CGRect(x: 50, y: 50, width: 400, height: 300),
            placed: [seat(cg: 249469, bounds: frame)]
        )
        XCTAssertEqual(v, .newSeat)
    }

    // MARK: - 소유 창이 불분명한 탭 처리

    func testReusedCgIDAfterPurgeDoesNotFold() {
        // 소멸 후 이력을 정리한 CG ID가 재사용되면 기하 정보가 일치할 때만 병합.
        let v = verdict(
            cg: 240522,
            bounds: CGRect(x: 50, y: 50, width: 400, height: 300),
            placed: [seat(cg: 249469, bounds: frame)]
        )
        XCTAssertEqual(v, .newSeat)
    }

    func testAmbiguousMembershipFoldsWithoutLearning() {
        // 같은 CG ID를 두 항목이 소유한 이력이 남으면 병합하되 소유 관계는 학습하지 않음.
        let v = verdict(
            cg: 240522,
            bounds: frame,
            placed: [
                seat(cg: 249469, bounds: frame, former: [240522]),
                seat(cg: 253982, bounds: frame.offsetBy(dx: 40, dy: 40), former: [240522]),
            ]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: nil, reason: .membership))
    }

    func testAmbiguousFrameMatchFoldsWithoutLearning() {
        // 프레임이 같은 항목이 여러 개이면 병합하되 소유 관계는 학습하지 않음.
        let v = verdict(
            cg: 240522,
            bounds: frame,
            placed: [seat(cg: 249469, bounds: frame), seat(cg: 253982, bounds: frame)]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: nil, reason: .exactFrame))
    }

    func testMembershipWinsOverGeometry() {
        // 다른 항목의 프레임과 일치해도 멤버십에 기록된 소유자 우선.
        let v = verdict(
            cg: 240522,
            bounds: frame,
            placed: [
                seat(cg: 249469, bounds: frame.offsetBy(dx: 500, dy: 0), former: [240522]),
                seat(cg: 253982, bounds: frame),
            ]
        )
        XCTAssertEqual(v, .fold(ownerActiveCgID: 249469, reason: .membership))
    }
}

/// 잘못 분리된 최소화 탭 항목은 다섯 조건을 모두 만족할 때만 해제.
/// 복원 후 AX에서 사라지고 CG에만 남은 항목을 정리하되 실제 창 보호.
final class PhantomSeatDecisionTests: XCTestCase {

    private func release(
        everSeenVisible: Bool = false,
        axAbsentFor: TimeInterval = 12,
        cgStillPresent: Bool = true,
        axReadSawWindows: Bool = true,
        siblings: Int = 1
    ) -> Bool {
        PhantomSeatDecision.shouldRelease(
            everSeenVisible: everSeenVisible,
            axAbsentFor: axAbsentFor,
            threshold: 10,
            cgStillPresent: cgStillPresent,
            axReadSawWindows: axReadSawWindows,
            axPresentSiblingCount: siblings
        )
    }

    func testReleasesWhenAllGatesPass() {
        XCTAssertTrue(release())
    }

    func testEverSeenVisibleProtectsRealWindow() {
        // 한 번이라도 보인 창은 최소화 후 AX에서 사라져도 보호.
        XCTAssertFalse(release(everSeenVisible: true))
    }

    func testUnderThresholdDoesNotRelease() {
        // 일시적인 AX 누락은 정리 대상으로 판단하지 않음.
        XCTAssertFalse(release(axAbsentFor: 9.9))
    }

    func testHungAppDoesNotRelease() {
        // 앱 정지 등으로 이번 AX 조회에 창이 하나도 없으면 유지.
        XCTAssertFalse(release(axReadSawWindows: false))
    }

    func testLoneSeatNeverReleases() {
        // 앱에 남은 유일한 항목은 보호.
        XCTAssertFalse(release(siblings: 0))
    }

    func testCgGoneIsNotHealingBusiness() {
        // CG에서도 사라진 창은 기존 닫힘 처리 경로에 위임.
        XCTAssertFalse(release(cgStillPresent: false))
    }

    func testEvaluationExportsAllFailedGates() {
        let evaluation = PhantomSeatDecision.evaluate(
            everSeenVisible: true,
            axAbsentFor: 9.9,
            threshold: 10,
            cgStillPresent: false,
            axReadSawWindows: false,
            axPresentSiblingCount: 0
        )

        XCTAssertFalse(evaluation.shouldRelease)
        XCTAssertEqual(
            evaluation.holdReasons,
            [
                .everSeenVisible,
                .absenceGraceNotElapsed,
                .cgMissing,
                .noEligibleWindows,
                .noAXPresentSibling,
            ]
        )
    }

    func testEvaluationExportsEachFailedGate() {
        let cases: [(PhantomSeatDecision.HoldReason, PhantomSeatDecision.Evaluation)] = [
            (
                .everSeenVisible,
                PhantomSeatDecision.evaluate(
                    everSeenVisible: true,
                    axAbsentFor: 10,
                    threshold: 10,
                    cgStillPresent: true,
                    axReadSawWindows: true,
                    axPresentSiblingCount: 1
                )
            ),
            (
                .absenceGraceNotElapsed,
                PhantomSeatDecision.evaluate(
                    everSeenVisible: false,
                    axAbsentFor: 9.9,
                    threshold: 10,
                    cgStillPresent: true,
                    axReadSawWindows: true,
                    axPresentSiblingCount: 1
                )
            ),
            (
                .cgMissing,
                PhantomSeatDecision.evaluate(
                    everSeenVisible: false,
                    axAbsentFor: 10,
                    threshold: 10,
                    cgStillPresent: false,
                    axReadSawWindows: true,
                    axPresentSiblingCount: 1
                )
            ),
            (
                .noEligibleWindows,
                PhantomSeatDecision.evaluate(
                    everSeenVisible: false,
                    axAbsentFor: 10,
                    threshold: 10,
                    cgStillPresent: true,
                    axReadSawWindows: false,
                    axPresentSiblingCount: 1
                )
            ),
            (
                .noAXPresentSibling,
                PhantomSeatDecision.evaluate(
                    everSeenVisible: false,
                    axAbsentFor: 10,
                    threshold: 10,
                    cgStillPresent: true,
                    axReadSawWindows: true,
                    axPresentSiblingCount: 0
                )
            ),
        ]

        for (reason, evaluation) in cases {
            XCTAssertFalse(evaluation.shouldRelease)
            XCTAssertEqual(evaluation.holdReasons, [reason])
        }
    }

    func testEvaluationHasNoHoldReasonsWhenAllGatesPass() {
        let evaluation = PhantomSeatDecision.evaluate(
            everSeenVisible: false,
            axAbsentFor: 10,
            threshold: 10,
            cgStillPresent: true,
            axReadSawWindows: true,
            axPresentSiblingCount: 1
        )

        XCTAssertTrue(evaluation.shouldRelease)
        XCTAssertTrue(evaluation.holdReasons.isEmpty)
    }
}

/// 다른 창으로 병합된 탭의 이전 항목 해제 검증.
/// AX에서 사라지고 CG에만 남은 탭이 새 대표 창의 프레임을 따를 때 중복 항목 정리.
final class TabMergeDecisionTests: XCTestCase {

    private func fk(_ b: CGRect?) -> String? {
        guard let b else { return nil }
        return
            "\(Int(b.origin.x.rounded())):\(Int(b.origin.y.rounded())):\(Int(b.size.width.rounded())):\(Int(b.size.height.rounded()))"
    }

    private func sibling(cg: CGWindowID, bounds: CGRect?, min: Bool = false) -> TabMergeDecision.AXPresentSeat {
        TabMergeDecision.AXPresentSeat(activeCgID: cg, bounds: bounds, isMinimized: min)
    }

    private let mergedFrame = CGRect(x: 297, y: 340, width: 1227, height: 504)
    private let oldFrame = CGRect(x: 268, y: 311, width: 1227, height: 504)

    func testMergedTabReleasesAndLearnsOwner() {
        // 저장한 AX 프레임은 이전 위치지만 CG 프레임은 현재 대표 창의 위치를 반영.
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: false,
            candidateCGBounds: mergedFrame,
            candidateSeatBounds: oldFrame,
            axPresentSeats: [sibling(cg: 21637, bounds: mergedFrame)],
            frameKey: fk
        )
        XCTAssertEqual(v, .release(ownerActiveCgID: 21637))
    }

    func testOnScreenCandidateIsNeverReleased() {
        // CG에 보이는 창은 AX에서 잠시 누락되어도 보호. 같은 프레임의 별도 창 허용.
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: true,
            candidateCGBounds: mergedFrame,
            candidateSeatBounds: mergedFrame,
            axPresentSeats: [sibling(cg: 21637, bounds: mergedFrame)],
            frameKey: fk
        )
        XCTAssertEqual(v, .retain)
    }

    func testNoCoFramedVisibleSiblingRetains() {
        // 화면 밖 후보에 같은 프레임의 보이는 대표 창이 없으면 기존 경로에서 판단.
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: false,
            candidateCGBounds: oldFrame,
            candidateSeatBounds: oldFrame,
            axPresentSeats: [sibling(cg: 21637, bounds: mergedFrame)],
            frameKey: fk
        )
        XCTAssertEqual(v, .retain)
    }

    func testMinimizedSiblingDoesNotOwn() {
        // 같은 프레임의 대표 후보도 최소화 상태이면 소유자로 인정하지 않음.
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: false,
            candidateCGBounds: mergedFrame,
            candidateSeatBounds: mergedFrame,
            axPresentSeats: [sibling(cg: 21637, bounds: mergedFrame, min: true)],
            frameKey: fk
        )
        XCTAssertEqual(v, .retain)
    }

    func testAmbiguousOwnersReleaseWithoutLearning() {
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: false,
            candidateCGBounds: mergedFrame,
            candidateSeatBounds: nil,
            axPresentSeats: [sibling(cg: 1, bounds: mergedFrame), sibling(cg: 2, bounds: mergedFrame)],
            frameKey: fk
        )
        XCTAssertEqual(v, .release(ownerActiveCgID: nil))
    }

    func testFallsBackToSeatBoundsWhenCGHasNoRect() {
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: false,
            candidateCGBounds: nil,
            candidateSeatBounds: mergedFrame,
            axPresentSeats: [sibling(cg: 21637, bounds: mergedFrame)],
            frameKey: fk
        )
        XCTAssertEqual(v, .release(ownerActiveCgID: 21637))
    }

    func testNoBoundsAtAllRetains() {
        let v = TabMergeDecision.verdict(
            candidateIsOnScreen: false,
            candidateCGBounds: nil,
            candidateSeatBounds: nil,
            axPresentSeats: [sibling(cg: 21637, bounds: mergedFrame)],
            frameKey: fk
        )
        XCTAssertEqual(v, .retain)
    }
}
