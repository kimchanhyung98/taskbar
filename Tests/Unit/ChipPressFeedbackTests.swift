import CoreGraphics
import XCTest

/// 누르는 즉시 시작하는 피드백의 최소 유지 시간과 해제 조건 검증.
final class ChipPressFeedbackTests: XCTestCase {

    // MARK: - 버튼 눌림의 최소 표시 시간

    /// 아주 짧은 클릭도 눌림 배율 0.93이 보이도록 최소 90ms 유지.
    func testVeryFastClickIsHeldUpToTheMinimum() {
        let hold = ChipPressDecision.holdAfterRelease(pressedAt: 100.0, releasedAt: 100.005)
        XCTAssertEqual(hold, ChipPressDecision.minimumHold - 0.005, accuracy: 1e-9)
    }

    /// 최소 유지 시간이 지난 클릭은 마우스를 놓는 즉시 해제.
    func testSlowClickReleasesImmediately() {
        XCTAssertEqual(
            ChipPressDecision.holdAfterRelease(pressedAt: 100.0, releasedAt: 100.5),
            0
        )
    }

    func testExactlyAtMinimumReleasesImmediately() {
        XCTAssertEqual(
            ChipPressDecision.holdAfterRelease(
                pressedAt: 100.0,
                releasedAt: 100.0 + ChipPressDecision.minimumHold
            ),
            0
        )
    }

    func testMissingPressTimestampHoldsFullMinimum() {
        XCTAssertEqual(
            ChipPressDecision.holdAfterRelease(pressedAt: nil, releasedAt: 100.0),
            ChipPressDecision.minimumHold
        )
    }

    /// 마우스를 놓은 시각이 누른 시각보다 빨라도 음수 지연 없이 최소 시간 유지.
    func testReleaseBeforePressNeverReturnsNegative() {
        let hold = ChipPressDecision.holdAfterRelease(pressedAt: 100.0, releasedAt: 99.0)
        XCTAssertEqual(hold, ChipPressDecision.minimumHold)
        XCTAssertGreaterThanOrEqual(hold, 0)
    }

    // MARK: - 버튼 눌림 시간과 축소 비율

    /// 제스처 취소로 onEnded가 누락된 경우에만 최대 유지 시간으로 강제 해제.
    /// 정상적인 길게 누르기를 방해하지 않도록 최소 유지 시간보다 충분히 길게 설정.
    func testWatchdogIsWellAboveMinimumHold() {
        XCTAssertGreaterThan(ChipPressDecision.maximumHold, ChipPressDecision.minimumHold * 5)
    }

    /// 눌림 상태의 배율 0.93 유지.
    func testPressedScaleMatchesPreviousLiteral() {
        XCTAssertEqual(ChipPressDecision.pressedScale, 0.93)
    }

    /// 최소 눌림 시간 90ms 유지.
    func testMinimumHoldMatchesPreviousTimer() {
        XCTAssertEqual(ChipPressDecision.minimumHold, 0.09, accuracy: 1e-9)
    }
}
