import CoreGraphics
import XCTest

/// 강제 탐색·생략 조건과 메모 무효화 경로 검증.
final class ScanProbeGateDecisionTests: XCTestCase {
    private let identity = ScanAdmissionDecision.ProcessIdentity(
        pid: 4242,
        startTimeSec: 1,
        startTimeUsec: 2,
        bundleID: "com.example.fixture"
    )

    private func conclusiveMemo(cgIDs: Set<CGWindowID> = [77]) -> ScanProbeGateDecision.Memo {
        ScanProbeGateDecision.Memo(identity: identity, lastCGIDs: cgIDs, verdictWasNoEligible: true)
    }

    private func input(
        captureFailed: Bool = false,
        cgWindowIDs: Set<CGWindowID> = [77],
        memo: ScanProbeGateDecision.Memo?,
        workspaceDirty: Bool = false,
        slowFullScanDue: Bool = false
    ) -> ScanProbeGateDecision.Input {
        ScanProbeGateDecision.Input(
            captureFailed: captureFailed,
            cgWindowIDs: cgWindowIDs,
            memo: memo,
            currentIdentity: identity,
            workspaceDirty: workspaceDirty,
            slowFullScanDue: slowFullScanDue
        )
    }

    func testCaptureFailureAlwaysProbes() {
        // CG 수집 실패와 빈 결과를 구분할 수 없으므로 유효한 메모가 있어도 탐색.
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(captureFailed: true, cgWindowIDs: [], memo: conclusiveMemo())),
            .probe(.captureFailed)
        )
    }

    func testSlowFullScanBypassesEverySkip() {
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(cgWindowIDs: [], memo: conclusiveMemo(), slowFullScanDue: true)),
            .probe(.fullScanDue)
        )
    }

    func testWorkspaceDirtyBypassesEverySkip() {
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(cgWindowIDs: [], memo: conclusiveMemo(), workspaceDirty: true)),
            .probe(.workspaceDirty)
        )
    }

    func testNoCGWindowsSkipsWithoutMemo() {
        // 최소화·숨김·다른 Space를 포함한 CG 전체 목록이 비면 진입 후보 없음.
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(cgWindowIDs: [], memo: nil)),
            .skipNoCGWindows
        )
    }

    func testNoMemoProbes() {
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(memo: nil)),
            .probe(.noMemo)
        )
    }

    func testIdentityChangeInvalidatesMemo() {
        // PID 재사용 시 시작 시간이 다른 메모 무효화.
        var stale = conclusiveMemo()
        stale.identity = ScanAdmissionDecision.ProcessIdentity(
            pid: 4242,
            startTimeSec: 9,
            startTimeUsec: 9,
            bundleID: "com.example.fixture"
        )
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(memo: stale)),
            .probe(.identityChanged)
        )
    }

    func testCGSetChangeInvalidatesMemo() {
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(cgWindowIDs: [77, 78], memo: conclusiveMemo(cgIDs: [77]))),
            .probe(.cgSetChanged)
        )
    }

    func testInconclusiveMemoProbes() {
        // 진입 후보 없음이 확정되지 않은 메모는 재탐색.
        var memo = conclusiveMemo()
        memo.verdictWasNoEligible = false
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(memo: memo)),
            .probe(.memoNotConclusive)
        )
    }

    func testIntactConclusiveMemoSkips() {
        XCTAssertEqual(
            ScanProbeGateDecision.verdict(input(memo: conclusiveMemo())),
            .skipMemoized
        )
    }
}
