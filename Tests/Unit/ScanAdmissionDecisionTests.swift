import XCTest

/// 적격 창이 있거나 창이 없음을 확인한 일반 앱을 등록하는 판정 검증.
/// 원본 AX 목록이 비어 있지 않아도 필터 결과가 비면 거부.
/// AX 조회 실패와 정상적인 빈 창 목록을 구분.
final class ScanAdmissionDecisionTests: XCTestCase {

    /// 실제 AXUIElement 생성 없이 적격 여부를 주입할 수 있는 대역 창.
    private struct FakeWindow: Equatable {
        let name: String
        let eligible: Bool
    }

    private func isEligible(_ w: FakeWindow) -> Bool { w.eligible }

    private let identityA = ScanAdmissionDecision.ProcessIdentity(
        pid: 4242,
        startTimeSec: 1_700_000_000,
        startTimeUsec: 123_456,
        bundleID: "com.example.app"
    )

    private func verdict(
        _ prepared: ScanAdmissionDecision.Prepared<FakeWindow>,
        probed: ScanAdmissionDecision.ProcessIdentity? = nil,
        current: ScanAdmissionDecision.ProcessIdentity? = nil,
        isRegularNonSelf: Bool = true,
        isTerminated: Bool = false,
        alreadyTracked: Bool = false
    ) -> ScanAdmissionDecision.Verdict {
        ScanAdmissionDecision.verdict(
            prepared,
            probedIdentity: probed ?? identityA,
            currentIdentity: current ?? identityA,
            isRegularNonSelf: isRegularNonSelf,
            isTerminated: isTerminated,
            alreadyTracked: alreadyTracked
        )
    }

    // MARK: - 추적할 창 선별

    /// 원본 창이 3개라도 모두 부적격이면 빈 필터 결과로 거부.
    func testRawWindowsPresentButNoneEligibleIsRejected() {
        let raw = [
            FakeWindow(name: "투명 패널", eligible: false),
            FakeWindow(name: "확장 창", eligible: false),
            FakeWindow(name: "시스템 내부 창", eligible: false),
        ]
        let prepared = ScanAdmissionDecision.prepare(rawWindows: raw, isEligible: isEligible)

        XCTAssertEqual(prepared.rawCount, 3)
        XCTAssertTrue(prepared.eligible.isEmpty)
        XCTAssertFalse(prepared.readFailed)
        XCTAssertEqual(verdict(prepared), .skipNoEligible)
    }

    /// 승인 결과에는 원본 배열 대신 필터를 통과한 창 자체만 전달.
    func testMixedWindowsCarryOnlyEligibleOnes() {
        let keeper = FakeWindow(name: "추적 대상", eligible: true)
        let raw = [FakeWindow(name: "제외 창 1", eligible: false), keeper, FakeWindow(name: "제외 창 2", eligible: false)]
        let prepared = ScanAdmissionDecision.prepare(rawWindows: raw, isEligible: isEligible)

        XCTAssertEqual(prepared.rawCount, 3)
        XCTAssertEqual(prepared.eligible, [keeper])
        XCTAssertEqual(verdict(prepared), .admit)
    }

    /// AX 읽기 실패와 정상적으로 확인한 빈 창 목록은 별도 결과로 판정.
    func testUnreadIsDistinctFromEmpty() {
        let unread = ScanAdmissionDecision.prepare(rawWindows: nil, isEligible: isEligible)
        XCTAssertTrue(unread.readFailed)
        XCTAssertEqual(unread.rawCount, 0)
        XCTAssertEqual(verdict(unread), .skipUnread)

        let empty = ScanAdmissionDecision.prepare(rawWindows: [FakeWindow](), isEligible: isEligible)
        XCTAssertFalse(empty.readFailed)
        XCTAssertEqual(verdict(empty), .admit)
        XCTAssertEqual(verdict(empty, isRegularNonSelf: false), .skipNotRegular)
        XCTAssertEqual(verdict(empty, isTerminated: true), .skipTerminated)
    }

    // MARK: - 프로세스 세대 일치 판정

    private func eligiblePrepared() -> ScanAdmissionDecision.Prepared<FakeWindow> {
        ScanAdmissionDecision.prepare(
            rawWindows: [FakeWindow(name: "추적 대상", eligible: true)],
            isEligible: isEligible
        )
    }

    func testSameIdentityAdmits() {
        XCTAssertEqual(verdict(eligiblePrepared(), probed: identityA, current: identityA), .admit)
    }

    func testDifferentPIDIsIdentityMismatch() {
        let other = ScanAdmissionDecision.ProcessIdentity(
            pid: 9999,
            startTimeSec: identityA.startTimeSec,
            startTimeUsec: identityA.startTimeUsec,
            bundleID: identityA.bundleID
        )
        XCTAssertEqual(verdict(eligiblePrepared(), probed: identityA, current: other), .skipIdentityMismatch)
    }

    func testDifferentBundleIDIsIdentityMismatch() {
        let other = ScanAdmissionDecision.ProcessIdentity(
            pid: identityA.pid,
            startTimeSec: identityA.startTimeSec,
            startTimeUsec: identityA.startTimeUsec,
            bundleID: "com.example.other"
        )
        XCTAssertEqual(verdict(eligiblePrepared(), probed: identityA, current: other), .skipIdentityMismatch)
    }

    /// PID와 번들 ID가 같아도 시작 시각의 초·마이크로초 중 하나가 다르면 다른 프로세스.
    func testDifferentStartTimeIsIdentityMismatch() {
        let laterSec = ScanAdmissionDecision.ProcessIdentity(
            pid: identityA.pid,
            startTimeSec: 1_700_000_099,
            startTimeUsec: identityA.startTimeUsec,
            bundleID: identityA.bundleID
        )
        XCTAssertEqual(verdict(eligiblePrepared(), probed: identityA, current: laterSec), .skipIdentityMismatch)

        let laterUsec = ScanAdmissionDecision.ProcessIdentity(
            pid: identityA.pid,
            startTimeSec: identityA.startTimeSec,
            startTimeUsec: 999_999,
            bundleID: identityA.bundleID
        )
        XCTAssertEqual(verdict(eligiblePrepared(), probed: identityA, current: laterUsec), .skipIdentityMismatch)
    }

    /// 한쪽 시작 시각을 확인하지 못하면 같은 프로세스임을 입증할 수 없어 다음 탐색까지 보류.
    func testMissingStartTimeOnOneSideIsIdentityMismatch() {
        let missing = ScanAdmissionDecision.ProcessIdentity(
            pid: identityA.pid,
            startTimeSec: nil,
            startTimeUsec: nil,
            bundleID: identityA.bundleID
        )
        XCTAssertEqual(verdict(eligiblePrepared(), probed: identityA, current: missing), .skipIdentityMismatch)
        XCTAssertEqual(verdict(eligiblePrepared(), probed: missing, current: identityA), .skipIdentityMismatch)
    }

    /// 양쪽 시작 시각이 없어도 동일한 프로세스라는 증거로 사용하지 않음.
    func testMissingStartTimeOnBothSidesIsIdentityMismatch() {
        let missing = ScanAdmissionDecision.ProcessIdentity(
            pid: identityA.pid,
            startTimeSec: nil,
            startTimeUsec: nil,
            bundleID: identityA.bundleID
        )
        XCTAssertEqual(verdict(eligiblePrepared(), probed: missing, current: missing), .skipIdentityMismatch)
    }

    // MARK: - 콜백 시점의 프로세스 상태 재확인

    func testAlreadyTrackedIsRejectedEvenWithEligibleWindows() {
        XCTAssertEqual(verdict(eligiblePrepared(), alreadyTracked: true), .skipAlreadyTracked)
    }

    func testTerminatedIsRejectedEvenWithEligibleWindows() {
        XCTAssertEqual(verdict(eligiblePrepared(), isTerminated: true), .skipTerminated)
    }

    func testNonRegularIsRejectedEvenWithEligibleWindows() {
        XCTAssertEqual(verdict(eligiblePrepared(), isRegularNonSelf: false), .skipNotRegular)
    }
}
