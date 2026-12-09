import CoreGraphics
import XCTest

final class WindowDisplayMoveTests: XCTestCase {
    private let a = WindowDisplayAttribution.Display(
        uuid: "A",
        cgFrame: CGRect(x: 0, y: 0, width: 1000, height: 800),
        visibleCGFrame: CGRect(x: 0, y: 25, width: 1000, height: 775)
    )
    private let b = WindowDisplayAttribution.Display(
        uuid: "B",
        cgFrame: CGRect(x: 1000, y: -200, width: 2000, height: 1200),
        visibleCGFrame: CGRect(x: 1000, y: -175, width: 2000, height: 1175)
    )

    @MainActor
    func testRepeatedDropsWaitForPriorAXWorkAndApplyOnlyLatestResult() async {
        let queue = WindowDisplayMoveQueue()
        for firstMoveSucceeded in [true, false] {
            let firstStarted = expectation(description: "첫 번째 창의 AX 쓰기 시작")
            let otherApplied = expectation(description: "다른 창의 이동 완료")
            let latestApplied = expectation(description: "첫 번째 창의 최신 이동 완료")
            let release = DispatchSemaphore(value: 0)
            let firstFinished = DispatchGroup()
            firstFinished.enter()

            queue.submit(windowID: 1) {
                firstStarted.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                firstFinished.leave()
                return firstMoveSucceeded
            } apply: { _ in
                XCTFail("이전 이동 결과가 최신 화면 귀속을 덮어씀")
            }
            await fulfillment(of: [firstStarted], timeout: 2)

            queue.submit(windowID: 1) {
                XCTAssertEqual(firstFinished.wait(timeout: .now()), .success, "앞선 AX 작업과 복원이 끝나야 함")
                return "C"
            } apply: { display in
                XCTAssertEqual(display, "C")
                latestApplied.fulfill()
            }
            queue.submit(windowID: 2) {
                "B"
            } apply: { display in
                XCTAssertEqual(display, "B")
                otherApplied.fulfill()
            }
            await fulfillment(of: [otherApplied], timeout: 2)
            release.signal()
            await fulfillment(of: [latestApplied], timeout: 2)
        }
    }

    @MainActor
    func testCancelAllDiscardsQueuedDropsAndPreservesInFlightWriteOrder() async {
        let queue = WindowDisplayMoveQueue()
        let started = expectation(description: "두 창에서 AX 이동 시작")
        started.expectedFulfillmentCount = 2
        let otherCancelled = expectation(description: "새 요청이 없는 창의 이동 취소")
        let latestApplied = expectation(description: "취소 후 새 이동 완료")
        let release = DispatchGroup()
        let firstFinished = DispatchGroup()
        release.enter()
        firstFinished.enter()
        for windowID: CGWindowID in [1, 2] {
            queue.submit(windowID: windowID) {
                started.fulfill()
                XCTAssertEqual(release.wait(timeout: .now() + 5), .success)
                XCTAssertTrue(Task.isCancelled)
                if windowID == 1 { firstFinished.leave() } else { otherCancelled.fulfill() }
            } apply: { _ in
                XCTFail("취소된 이동 결과가 반영됨")
            }
        }
        await fulfillment(of: [started], timeout: 2)

        queue.submit(windowID: 1) {
            XCTFail("대기 중에 취소된 요청이 AX 쓰기를 시작함")
        } apply: { _ in
            XCTFail("대기 중에 취소된 이동 결과가 반영됨")
        }
        queue.cancelAll()
        queue.submit(windowID: 1) {
            XCTAssertEqual(firstFinished.wait(timeout: .now()), .success, "취소 전 시작한 AX 쓰기가 먼저 끝나야 함")
        } apply: { _ in
            latestApplied.fulfill()
        }
        release.leave()
        await fulfillment(of: [otherCancelled, latestApplied], timeout: 2)
    }

    @MainActor
    func testCancelledPartialAXWriteRestoresSizeAndPositionBeforeReturning() async {
        let table = WindowDisplayAttribution.Table(displays: [a, b], primaryUUID: a.uuid)
        let original = CGRect(x: 1100, y: -100, width: 1600, height: 900)
        let destination = WindowDisplayMove.targetFrame(window: original, from: b, to: a)
        var actual = original
        var writes: [CGRect] = []
        let result = await Task {
            WindowDisplayMove.perform(
                window: original,
                previousDisplayUUID: a.uuid,
                target: a,
                table: table,
                readFrame: { actual },
                setFrame: { requested in
                    writes.append(requested)
                    if requested == destination {
                        actual.size = requested.size
                        withUnsafeCurrentTask { $0?.cancel() }
                        return nil
                    }
                    actual = requested
                    return actual
                }
            )
        }.value
        guard case .failed(let previous) = result else { return XCTFail("부분 적용된 이동을 실패로 처리해야 함") }
        XCTAssertEqual(previous, b.uuid)
        XCTAssertEqual(writes, [destination, original])
        XCTAssertEqual(actual, original)
    }

    /// AppKit이 위치를 조금 보정해도 목적 화면에 속하면 성공. 원래 화면으로 돌아온 경우 실패.
    func testLandedOnTargetJudgesByDisplayNotByPixels() {
        let table = WindowDisplayAttribution.Table(displays: [a, b], primaryUUID: "A")
        let nudged = CGRect(x: 1106, y: -70, width: 400, height: 300)  // 요청 프레임에서 가로 6pt, 세로 5pt 보정.
        XCTAssertTrue(WindowDisplayMove.landedOnTarget(actual: nudged, target: "B", table: table))
        let stayed = CGRect(x: 100, y: 125, width: 400, height: 300)
        XCTAssertFalse(WindowDisplayMove.landedOnTarget(actual: stayed, target: "B", table: table))
    }

    func testKeepsOffsetFromSourceVisibleOrigin() {
        let window = CGRect(x: 100, y: 125, width: 400, height: 300)  // A의 사용 가능 영역에서 (100, 100)만큼 이동한 위치.
        let moved = WindowDisplayMove.targetFrame(window: window, from: a, to: b)
        XCTAssertEqual(moved, CGRect(x: 1100, y: -75, width: 400, height: 300))
    }

    func testClampsIntoTargetVisibleArea() {
        let window = CGRect(x: 1900, y: 800, width: 400, height: 300)  // B의 오른쪽 아래 경계 밖에 위치.
        let moved = WindowDisplayMove.targetFrame(window: window, from: b, to: a)
        XCTAssertEqual(moved, CGRect(x: 600, y: 500, width: 400, height: 300))
        XCTAssertTrue(a.visibleCGFrame.contains(moved))
    }

    func testShrinksWindowLargerThanTarget() {
        let window = CGRect(x: 1000, y: -175, width: 1800, height: 1000)
        let moved = WindowDisplayMove.targetFrame(window: window, from: b, to: a)
        XCTAssertEqual(moved.size, CGSize(width: 1000, height: 775))
        XCTAssertEqual(moved.origin, a.visibleCGFrame.origin)
    }

    func testUnknownSourceCentersInTarget() {
        let window = CGRect(x: 5000, y: 5000, width: 400, height: 300)
        let moved = WindowDisplayMove.targetFrame(window: window, from: nil, to: a)
        XCTAssertEqual(moved.midX, a.visibleCGFrame.midX, accuracy: 1)
        XCTAssertEqual(moved.midY, a.visibleCGFrame.midY, accuracy: 1)
        XCTAssertEqual(moved.size, window.size)
    }
}
