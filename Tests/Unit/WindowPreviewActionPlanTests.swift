import CoreGraphics
import XCTest

final class WindowPreviewActionPlanTests: XCTestCase {
    func testLiveWindowRequiresTheRequestedPIDAndRealWindowNumberTogether() {
        let windows: [[String: Any]] = [
            [kCGWindowOwnerPID as String: 42, kCGWindowNumber as String: 7],
            [kCGWindowOwnerPID as String: 99, kCGWindowNumber as String: 8],
        ]
        XCTAssertTrue(WindowPreviewActionPlan.containsWindow(pid: 42, cgWindowID: 7, in: windows))
        XCTAssertFalse(WindowPreviewActionPlan.containsWindow(pid: 42, cgWindowID: 8, in: windows))
        XCTAssertFalse(WindowPreviewActionPlan.containsWindow(pid: 99, cgWindowID: 7, in: windows))
        XCTAssertFalse(WindowPreviewActionPlan.containsWindow(pid: 42, cgWindowID: 0, in: windows))
        XCTAssertFalse(WindowPreviewActionPlan.containsWindow(pid: 0, cgWindowID: 7, in: windows))
        XCTAssertFalse(WindowPreviewActionPlan.containsWindow(pid: 42, cgWindowID: 7, in: []))
        XCTAssertFalse(
            WindowPreviewActionPlan.containsWindow(
                pid: 42,
                cgWindowID: 7,
                in: [[kCGWindowNumber as String: 7]]
            )
        )
    }

    func testStalePreviewDoesNotEvenCaptureAWindow() {
        for action in [WindowPreviewAction.activate, .close] {
            var captured = false
            let success = WindowPreviewActionPlan.execute(
                action: action,
                isCurrent: { false },
                capture: {
                    captured = true
                    return 7
                },
                activate: { _ in
                    XCTFail("오래된 창을 활성화하면 안 됨")
                    return true
                },
                close: { _ in
                    XCTFail("오래된 창을 닫으면 안 됨")
                    return true
                }
            )
            XCTAssertFalse(success)
            XCTAssertFalse(captured)
        }
    }

    func testRepresentativeChangeDuringCaptureCancelsBothActions() {
        for action in [WindowPreviewAction.activate, .close] {
            var representative = 7
            let success = WindowPreviewActionPlan.execute(
                action: action,
                isCurrent: { representative == 7 },
                capture: {
                    representative = 8
                    return 7
                },
                activate: { _ in
                    XCTFail("대표 창이 바뀐 요청을 실행하면 안 됨")
                    return true
                },
                close: { _ in
                    XCTFail("대표 창이 바뀐 요청을 실행하면 안 됨")
                    return true
                }
            )
            XCTAssertFalse(success)
        }
    }

    func testMissingExactHandleDoesNotUseAnActionFallback() {
        for action in [WindowPreviewAction.activate, .close] {
            let success = WindowPreviewActionPlan.execute(
                action: action,
                isCurrent: { true },
                capture: { nil as Int? },
                activate: { _ in
                    XCTFail("창 탐색 실패를 앱 활성화로 대체하면 안 됨")
                    return true
                },
                close: { _ in
                    XCTFail("창 탐색 실패를 다른 닫기로 대체하면 안 됨")
                    return true
                }
            )
            XCTAssertFalse(success)
        }
    }

    func testCloseTargetsOneExactHandleAndDoesNotActivateEvenOnFailure() {
        for closeSucceeds in [true, false] {
            var closed: [Int] = []
            let success = WindowPreviewActionPlan.execute(
                action: .close,
                isCurrent: { true },
                capture: { 7 },
                activate: { _ in
                    XCTFail("닫기를 다른 활성화로 대체하면 안 됨")
                    return true
                },
                close: {
                    closed.append($0)
                    return closeSucceeds
                }
            )
            XCTAssertEqual(success, closeSucceeds)
            XCTAssertEqual(closed, [7])
        }
    }

    func testActivationTargetsOneExactHandleAndDoesNotCloseEvenOnFailure() {
        for activationSucceeds in [true, false] {
            var activated: [Int] = []
            let success = WindowPreviewActionPlan.execute(
                action: .activate,
                isCurrent: { true },
                capture: { 7 },
                activate: {
                    activated.append($0)
                    return activationSucceeds
                },
                close: { _ in
                    XCTFail("활성화를 닫기로 대체하면 안 됨")
                    return true
                }
            )
            XCTAssertEqual(success, activationSucceeds)
            XCTAssertEqual(activated, [7])
        }
    }
}
