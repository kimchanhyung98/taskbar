import AppKit
import XCTest

@testable import Taskbar

/// 실제 화면 대신 수동 시계와 취소를 무시하는 캡처 대역으로 비동기 순서 검증.
@MainActor
final class WindowPreviewSessionTests: XCTestCase {
    func testColdCaptureStartsAfterFourHundredMillisecondsWithoutRestartingForGeometry() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.3)
        fixture.enter("a", x: 40, title: "새 제목")
        await fixture.advance(0.099)
        XCTAssertTrue(fixture.capturer.requests.isEmpty)
        await fixture.advance(0.001)

        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(fixture.capturer.requests.first?.tooltip.anchorVisibleRect.minX, 40)
        XCTAssertEqual(fixture.capturer.requests.first?.tooltip.title, "새 제목")
        XCTAssertEqual(fixture.permissionReads, 1)
    }

    func testColdExitDiscardsElapsedDwellAndCancelledTimerCannotCapture() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.3)
        fixture.session.exit(chipID: "a", surfaceID: "left")
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        await fixture.advance(0.09)
        fixture.enter("a")
        await fixture.advance(0.01)
        XCTAssertTrue(fixture.capturer.requests.isEmpty)
        await fixture.advance(0.389)
        XCTAssertTrue(fixture.capturer.requests.isEmpty)
        await fixture.advance(0.001)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
    }

    func testColdExitDuringCaptureRejectsItsLateImage() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        fixture.session.exit(chipID: "a", surfaceID: "left")
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        await fixture.complete(0, image: makeImage())

        XCTAssertTrue(fixture.presentations.isEmpty)
        XCTAssertEqual(fixture.holds, [.init("left", true), .init("left", false)])
        XCTAssertEqual(fixture.capturer.cancelledAtCompletion, [true])
    }

    func testWarmCardsCaptureImmediatelyAndKeepOnlyTheLatestPendingTarget() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.enter("b")
        await fixture.settle()
        fixture.enter("c")
        fixture.enter("d")
        await fixture.settle()

        XCTAssertEqual(fixture.capturer.ids, ["a", "b"])
        await fixture.complete(1, image: makeImage())
        XCTAssertEqual(fixture.capturer.ids, ["a", "b", "d"])
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
        XCTAssertEqual(fixture.presentations.map(\.request.tooltip.chipID), ["a"])
        await fixture.complete(2, image: makeImage())
        XCTAssertEqual(fixture.presentations.map(\.request.tooltip.chipID), ["a", "d"])
    }

    func testSupersededCaptureTaskDoesNotCallTheServiceBeforeItStarts() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.enter("b")
        fixture.enter("c")
        XCTAssertEqual(fixture.permissionReads, 1)
        await fixture.settle()

        XCTAssertEqual(fixture.permissionReads, 2)
        XCTAssertEqual(fixture.capturer.ids, ["a", "c"])
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testSlowCaptureShowsTheCurrentCardWithoutReleasingTheCaptureSlot() async {
        for switchesScreen in [false, true] {
            let fixture = fixture()
            fixture.enter("a")
            await fixture.advance(0.4)
            if switchesScreen {
                fixture.enter("b", surface: "right")
                await fixture.advance(0.4)
            }
            await fixture.advance(1.59)
            XCTAssertTrue(fixture.presentations.isEmpty)
            await fixture.advance(0.01)
            XCTAssertEqual(fixture.presentations.last?.request.tooltip.chipID, switchesScreen ? "b" : "a")
            XCTAssertEqual(fixture.presentations.last?.request.surfaceID, switchesScreen ? "right" : "left")
            XCTAssertNil(fixture.presentations.last?.image)
            XCTAssertEqual(fixture.capturer.ids, ["a"])
            await fixture.advance(5)
            XCTAssertEqual(fixture.presentations.count, 1)
            let image = makeImage()
            await fixture.complete(0, image: image)
            if switchesScreen {
                XCTAssertNil(fixture.presentations.last?.image)
                XCTAssertEqual(fixture.capturer.ids, ["a", "b"])
                await fixture.complete(1, image: image)
            }
            XCTAssertTrue(fixture.presentations.last?.image === image)
            XCTAssertEqual(fixture.capturer.maximumActive, 1)
        }
    }

    func testMinimizedOrHiddenWindowUsesOneStillAndDropsItOnPermissionLoss() async throws {
        let fixture = fixture()
        fixture.enter("a", isMinimizedOrHidden: true)
        await fixture.advance(0.4)
        let image = makeImage()
        await fixture.complete(0, image: image)
        let source = try XCTUnwrap(fixture.capturer.sources.first)
        await fixture.advance(3)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(source.liveStarts, 0)
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertTrue(fixture.presentations.last?.image === image)
        fixture.permitted = false
        await fixture.advance(1)
        XCTAssertNil(fixture.presentations.last?.image)
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
    }

    func testRestoreDuringFirstStillDiscardsLateCaptureWithoutRepeatingDwell() async {
        let fixture = fixture()
        fixture.enter("a", isMinimizedOrHidden: true)
        await fixture.advance(0.4)
        fixture.enter("a")
        await fixture.complete(0, image: makeImage())
        XCTAssertTrue(fixture.presentations.isEmpty)
        XCTAssertEqual(fixture.capturer.cancelledAtCompletion, [true])
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        let fresh = makeImage()
        await fixture.complete(1, image: fresh)
        XCTAssertTrue(fixture.presentations.last?.image === fresh)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testLiveToStillToLiveWhileHoveringKeepsTheSameWindow() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        var request = try XCTUnwrap(fixture.presentations.last?.request.tooltip)
        fixture.session.enterPanel(surfaceID: "left")
        request.isMinimizedOrHidden = true
        fixture.session.refreshMetadata(request, surfaceID: "left")
        source.yield(makeImage())
        await fixture.settle()
        XCTAssertEqual(source.closeCalls, 1)
        let still = makeImage()
        await fixture.complete(2, image: still)
        await fixture.advance(2)
        XCTAssertTrue(fixture.presentations.last?.image === still)
        XCTAssertEqual(fixture.capturer.requests.count, 3)
        request.isMinimizedOrHidden = false
        fixture.session.refreshMetadata(request, surfaceID: "left")
        await fixture.settle()
        await fixture.complete(3, image: makeImage())
        await fixture.advance(0.8)
        await fixture.complete(4, image: makeImage())
        await fixture.advance(0.6)
        XCTAssertEqual(fixture.capturer.sources.map(\.liveStarts), [1, 0, 1])
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
        XCTAssertTrue(fixture.dismissals.isEmpty)
    }

    func testSuspensionBeforeMinimizeNotificationRecapturesOnceAndRestoresFromChip() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        var request = try XCTUnwrap(fixture.presentations.last?.request.tooltip)
        source.finish()
        await fixture.settle()
        XCTAssertNil(fixture.presentations.last?.image)
        request.isMinimizedOrHidden = true
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.settle()
        await fixture.complete(2, image: makeImage())
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(2)
        XCTAssertEqual(fixture.capturer.requests.count, 3)
        XCTAssertNotNil(fixture.presentations.last?.image)
        request.isMinimizedOrHidden = false
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.settle()
        XCTAssertEqual(fixture.capturer.requests.count, 4)
        await fixture.complete(3, image: makeImage())
        await fixture.advance(1.5)
        XCTAssertEqual(fixture.capturer.sources.last?.liveStarts, 1)
    }

    func testGroupSelectionDropsOldFrameAndKeepsThePanelDuringCapture() async throws {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        var first = try XCTUnwrap(fixture.presentations.last?.request.tooltip)
        let a = try XCTUnwrap(first.previewTarget)
        let b = WindowPreviewTarget(slotID: "b", actionWindowID: "b", cgWindowID: 98, pid: a.pid)
        first.groupMembers = [.init(target: a, title: "A"), .init(target: b, title: "B")]
        fixture.session.refreshMetadata(first, surfaceID: "left")
        fixture.session.enterPanel(surfaceID: "left")
        await fixture.advance(0.4)
        let second = try XCTUnwrap(first.selecting(b))
        fixture.session.enter(second, surfaceID: "left", scale: 2, fromGroupPanel: true)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.previewTitle, "B")
        XCTAssertNil(fixture.presentations.last?.image)
        XCTAssertEqual(first.retainingSelection(from: second), second)
        XCTAssertTrue(fixture.dismissals.isEmpty)
        fixture.session.exit(chipID: first.chipID, surfaceID: "left")
        await fixture.advance(0.3)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        await fixture.complete(1, image: makeImage())
        XCTAssertNil(fixture.presentations.last?.image)
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.previewTarget, b)
        let nextImage = makeImage()
        await fixture.complete(2, image: nextImage)
        XCTAssertTrue(fixture.presentations.last?.image === nextImage)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testGroupSnapshotsAreSerialAndOnlyTheSelectedWindowStartsLiveCapture() async throws {
        let fixture = fixture()
        fixture.enter("a")
        let a = WindowPreviewTarget(slotID: "a", actionWindowID: "a", cgWindowID: 97, pid: 100)
        let b = WindowPreviewTarget(slotID: "b", actionWindowID: "b", cgWindowID: 98, pid: 100)
        let request = WindowTitleTooltipRequest(
            chipID: "a",
            title: "A",
            anchorVisibleRect: CGRect(x: 0, y: 10, width: 100, height: 30),
            previewTarget: a,
            groupMembers: [.init(target: a, title: "A"), .init(target: b, title: "B")]
        )
        fixture.groupTargets = [a, b]
        fixture.session.refreshMetadata(request, surfaceID: "left")
        await fixture.advance(0.4)
        let first = makeImage()
        await fixture.complete(0, image: first)
        XCTAssertEqual(fixture.capturer.requests.map(\.tooltip.previewTarget), [a, b])
        let second = makeImage()
        await fixture.complete(1, image: second)
        XCTAssertTrue(fixture.session.groupImages[a] === first)
        XCTAssertTrue(fixture.session.groupImages[b] === second)
        XCTAssertEqual(fixture.capturer.sources[1].closeCalls, 1)
        await fixture.advance(0.4)
        await fixture.complete(2, image: first)
        await fixture.advance(0.6)
        XCTAssertEqual(fixture.capturer.sources.map(\.liveStarts), [1, 0])
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
        fixture.session.dismiss()
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
    }

    func testDismissDuringGroupCaptureDiscardsLateImageAndDoesNotStartAnotherCapture() async throws {
        let fixture = fixture()
        fixture.enter("a")
        let a = WindowPreviewTarget(slotID: "a", actionWindowID: "a", cgWindowID: 97, pid: 100)
        let b = WindowPreviewTarget(slotID: "b", actionWindowID: "b", cgWindowID: 98, pid: 100)
        let request = WindowTitleTooltipRequest(
            chipID: "a",
            title: "A",
            anchorVisibleRect: CGRect(x: 0, y: 10, width: 100, height: 30),
            previewTarget: a,
            groupMembers: [.init(target: a, title: "A"), .init(target: b, title: "B")]
        )
        fixture.groupTargets = [a, b]
        fixture.session.refreshMetadata(request, surfaceID: "left")
        await fixture.advance(0.4)
        await fixture.complete(0, image: makeImage())
        let count = fixture.presentations.count
        fixture.session.dismiss()
        await fixture.complete(1, image: makeImage())
        XCTAssertEqual(fixture.presentations.count, count)
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
    }

    func testMetadataRemovalReleasesOnlyImagesNoLongerVisible() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        let first = makeImage()
        await fixture.complete(0, image: first)
        await fixture.complete(1, image: makeImage())

        let updated = fixture.groupRequest(["a"])
        fixture.session.refreshMetadata(updated, surfaceID: "left")

        XCTAssertEqual(fixture.session.groupImages.count, 1)
        XCTAssertTrue(fixture.session.groupImages[updated.previewTarget!] === first)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
    }

    func testNewVisibleMemberGetsAnImageWithoutChangingSelectionOrRestartingForTitles() async throws {
        let fixture = fixture()
        var request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        await fixture.complete(0, image: makeImage())
        await fixture.complete(1, image: makeImage())
        await fixture.advance(0.4)
        await fixture.complete(2, image: makeImage())
        await fixture.advance(0.6)
        let original = fixture.capturer.sources[0]
        XCTAssertEqual(original.liveStarts, 1)
        request.previewTitle = "Renamed"
        fixture.session.refreshMetadata(request, surfaceID: "left")
        await fixture.settle()
        XCTAssertEqual(original.closeCalls, 0)
        XCTAssertEqual(fixture.capturer.requests.count, 3)

        let updated = fixture.groupRequest(["a", "b", "c"])
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        await fixture.settle()
        XCTAssertEqual(original.closeCalls, 1)
        await fixture.complete(3, image: makeImage())
        let added = makeImage()
        await fixture.complete(4, image: added)
        XCTAssertTrue(fixture.session.groupImages[updated.groupMembers[2].target] === added)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.previewTarget, updated.previewTarget)
        await fixture.advance(1.4)
        XCTAssertEqual(fixture.capturer.sources[2].liveStarts, 1)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testDueSelectedStageTakesPriorityBeforeRemainingSiblingAndLiveCapture() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b", "c"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        await fixture.complete(0, image: makeImage())
        await fixture.advance(1)
        XCTAssertEqual(fixture.capturer.requests.map(\.tooltip.previewTarget), Array(fixture.groupTargets.prefix(2)))
        XCTAssertEqual(fixture.capturer.sources[0].liveStarts, 0)

        await fixture.complete(1, image: makeImage())

        XCTAssertEqual(fixture.capturer.sources[0].liveStarts, 0)
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.previewTarget, request.previewTarget)
        await fixture.complete(2, image: makeImage())
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.previewTarget, request.groupMembers[2].target)
        let last = makeImage()
        await fixture.complete(3, image: last)
        XCTAssertTrue(fixture.session.groupImages[request.groupMembers[2].target] === last)
        XCTAssertEqual(fixture.capturer.sources[0].liveStarts, 1)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testNewVisibleMemberIsCapturedEvenWhenSelectedRecaptureMissesLiveDeadline() async throws {
        let fixture = fixture()
        let original = try await fixture.showLive("a", image: makeImage())
        let updated = fixture.groupRequest(["a", "b"])
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        await fixture.settle()
        XCTAssertEqual(original.closeCalls, 1)
        await fixture.advance(2)
        await fixture.complete(2, image: makeImage())
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.previewTarget, updated.previewTarget)
        await fixture.complete(3, image: makeImage())
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.previewTarget, updated.groupMembers[1].target)
        let added = makeImage()
        await fixture.complete(4, image: added)
        XCTAssertTrue(fixture.session.groupImages[updated.groupMembers[1].target] === added)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.previewTarget, updated.previewTarget)
        XCTAssertEqual(fixture.capturer.sources[1].liveStarts, 1)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testPermissionLossClearsVisibleImagesWhileAnotherSiblingCaptureIsPending() async {
        for firstSucceeds in [false, true] {
            let fixture = fixture()
            let request = fixture.groupRequest(["a", "b", "c"])
            fixture.session.enter(request, surfaceID: "left", scale: 1)
            await fixture.advance(0.4)
            await fixture.complete(0, image: firstSucceeds ? makeImage() : nil)
            let sibling = makeImage()
            await fixture.complete(1, image: sibling)
            XCTAssertTrue(fixture.session.groupImages[request.groupMembers[1].target] === sibling)
            XCTAssertEqual(fixture.capturer.requests.count, 3)

            fixture.permitted = false
            await fixture.advance(1)

            XCTAssertTrue(fixture.session.groupImages.isEmpty)
            XCTAssertNil(fixture.presentations.last?.image)
            await fixture.complete(2, image: makeImage())
            XCTAssertTrue(fixture.session.groupImages.isEmpty)
            XCTAssertEqual(fixture.capturer.requests.count, 3)
            XCTAssertEqual(fixture.capturer.maximumActive, 1)
        }
    }

    func testRetainedImagesAreClearedWhileNewMemberRecaptureIsPending() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        await fixture.complete(0, image: makeImage())
        await fixture.complete(1, image: makeImage())
        let updated = fixture.groupRequest(["a", "b", "c"])
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        await fixture.settle()
        XCTAssertEqual(fixture.session.groupImages.count, 2)
        XCTAssertEqual(fixture.capturer.requests.count, 3)

        fixture.permitted = false
        await fixture.advance(1)

        XCTAssertTrue(fixture.session.groupImages.isEmpty)
        XCTAssertNil(fixture.presentations.last?.image)
        await fixture.complete(2, image: makeImage())
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
        XCTAssertEqual(fixture.capturer.requests.count, 3)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testFailedSelectedSnapshotStillCapturesSiblingsAndClearsThemOnPermissionLoss() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        await fixture.complete(0, image: nil)
        let sibling = makeImage()
        await fixture.complete(1, image: sibling)
        XCTAssertNil(fixture.presentations.last?.image)
        XCTAssertTrue(fixture.session.groupImages[request.groupMembers[1].target] === sibling)
        await fixture.advance(2)
        XCTAssertEqual(fixture.capturer.requests.count, 2)

        fixture.permitted = false
        await fixture.advance(1)

        XCTAssertTrue(fixture.session.groupImages.isEmpty)
        XCTAssertNil(fixture.presentations.last?.image)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testSelectedRefreshOrLiveFailureKeepsSiblingsUntilPermissionLoss() async throws {
        for duringLive in [false, true] {
            let fixture = fixture()
            let request = fixture.groupRequest(["a", "b"])
            let sibling = request.groupMembers[1].target
            let image = makeImage()
            fixture.session.enter(request, surfaceID: "left", scale: 1)
            await fixture.advance(0.4)
            await fixture.complete(0, image: makeImage())
            await fixture.complete(1, image: image)
            await fixture.advance(0.4)
            if duringLive {
                await fixture.complete(2, image: makeImage())
                await fixture.advance(0.6)
                let source = try XCTUnwrap(fixture.capturer.sources.first)
                XCTAssertEqual(source.liveStarts, 1)
                source.finish()
                await fixture.settle()
            } else {
                await fixture.complete(2, image: nil)
            }
            XCTAssertNil(fixture.presentations.last?.image)
            XCTAssertEqual(fixture.session.groupImages.count, 1)
            XCTAssertTrue(fixture.session.groupImages[sibling] === image)
            await fixture.advance(2)
            XCTAssertTrue(fixture.session.groupImages[sibling] === image)
            XCTAssertEqual(fixture.capturer.requests.count, 3)
            fixture.permitted = false
            await fixture.advance(1)
            XCTAssertTrue(fixture.session.groupImages.isEmpty)
        }
    }

    func testPermissionWatchResumesAfterRefreshFailureAndSlowSiblingCapture() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        // 첫 이미지가 늦게 도착하면 보조 창보다 선택한 창의 갱신을 먼저 시도.
        await fixture.advance(0.4)
        await fixture.advance(0.5)
        await fixture.complete(0, image: makeImage())
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.previewTarget, request.previewTarget)
        await fixture.complete(1, image: nil)
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
        await fixture.advance(1)
        let sibling = makeImage()
        await fixture.complete(2, image: sibling)
        XCTAssertTrue(fixture.session.groupImages[request.groupMembers[1].target] === sibling)
        fixture.permitted = false
        await fixture.advance(1)
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
    }

    func testPermissionLossAfterFirstFailureDoesNotCaptureSiblingWindows() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        fixture.permitted = false
        await fixture.complete(0, image: nil)
        await fixture.advance(2)

        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertTrue(fixture.session.groupImages.isEmpty)
        XCTAssertNil(fixture.presentations.last?.image)
    }

    func testFailedSiblingSnapshotIsNotRetriedDuringSelectedRefresh() async {
        let fixture = fixture()
        let request = fixture.groupRequest(["a", "b"])
        fixture.session.enter(request, surfaceID: "left", scale: 1)
        await fixture.advance(0.4)
        await fixture.complete(0, image: makeImage())
        await fixture.complete(1, image: nil)
        await fixture.advance(0.4)
        await fixture.complete(2, image: makeImage())
        await fixture.advance(0.6)

        XCTAssertEqual(fixture.capturer.requests.count, 3)
        XCTAssertEqual(fixture.capturer.sources[0].liveStarts, 1)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testReturningToSameTargetDoesNotAcceptAnEarlierGeneration() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        fixture.enter("b")
        fixture.enter("a")
        await fixture.advance(0.4)
        await fixture.complete(0, image: makeImage())

        XCTAssertTrue(fixture.presentations.isEmpty)
        XCTAssertEqual(fixture.capturer.ids, ["a", "a"])
        await fixture.complete(1, image: makeImage())
        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertEqual(fixture.presentations.first?.request.tooltip.chipID, "a")
    }

    func testDismissKeepsTheCaptureSlotUntilNoncooperativeWorkFinishes() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        fixture.enter("b")
        fixture.enter("c")
        fixture.session.dismiss()
        fixture.enter("d", surface: "right")
        await fixture.advance(0.4)

        XCTAssertEqual(fixture.capturer.ids, ["a"])
        await fixture.complete(0, image: makeImage())
        XCTAssertEqual(fixture.capturer.ids, ["a", "d"])
        XCTAssertTrue(fixture.presentations.isEmpty)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testCaptureCompletionUsesLatestTitleAndAnchorWithoutAnotherCapture() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        fixture.enter("a", x: 70, title: "갱신된 전체 제목")
        await fixture.complete(0, image: makeImage())

        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.anchorVisibleRect.minX, 70)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.title, "갱신된 전체 제목")
        XCTAssertTrue(fixture.dismissals.isEmpty)
    }

    func testQueuedCaptureUsesTheLatestAnchorForValidation() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.enter("b")
        fixture.currentPredicate = { $0.tooltip.chipID != "b" || $0.tooltip.anchorVisibleRect.minX == 50 }
        fixture.enter("b", x: 50)
        await fixture.settle()

        XCTAssertEqual(fixture.capturer.ids, ["a", "b"])
        XCTAssertEqual(fixture.capturer.requests.last?.tooltip.anchorVisibleRect.minX, 50)
        XCTAssertEqual(fixture.presentations.count, 1)
    }

    func testPresentedImageRepositionsWithoutHidingOrRecapturing() async {
        let fixture = fixture()
        let image = makeImage()
        await fixture.show("a", image: image)
        fixture.enter("a")
        XCTAssertEqual(fixture.presentations.count, 1)
        fixture.enter("a", x: 90)
        fixture.session.revalidate()

        XCTAssertEqual(fixture.presentations.count, 2)
        XCTAssertTrue(fixture.presentations.last?.image === image)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.anchorVisibleRect.minX, 90)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(fixture.permissionReads, 1)
        XCTAssertTrue(fixture.dismissals.isEmpty)
    }

    func testMetadataRefreshPreservesDwellAndExitDeadlinesWithoutRevalidatingPointer() async {
        let fixture = fixture()
        let target = WindowPreviewTarget(slotID: "a", actionWindowID: "a", cgWindowID: 97, pid: 100)
        let updated = WindowTitleTooltipRequest(
            chipID: "a",
            title: "새 제목",
            anchorVisibleRect: CGRect(x: 50, y: 10, width: 100, height: 30),
            previewTarget: target,
            previewTitle: "새 제목"
        )
        fixture.enter("a")
        await fixture.advance(0.3)
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        await fixture.advance(0.099)
        XCTAssertTrue(fixture.capturer.requests.isEmpty)
        await fixture.advance(0.001)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(fixture.capturer.requests.first?.tooltip, updated)
        await fixture.complete(0, image: makeImage())

        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.1)
        let moved = WindowTitleTooltipRequest(
            chipID: "a",
            title: "패널 이동 중 변경",
            anchorVisibleRect: CGRect(x: 90, y: 10, width: 100, height: 30),
            previewTarget: target,
            previewTitle: "패널 이동 중 변경"
        )
        var revalidatedPointer = false
        fixture.currentPredicate = { _ in
            revalidatedPointer = true
            return false
        }
        fixture.session.refreshMetadata(moved, surfaceID: "left")
        fixture.session.refreshMetadata(moved, surfaceID: "left")
        XCTAssertFalse(revalidatedPointer)
        XCTAssertEqual(fixture.presentations.count, 2)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip, moved)
        XCTAssertEqual(fixture.presentations.last?.validation, .required)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(fixture.permissionReads, 1)
        await fixture.advance(0.099)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        await fixture.advance(0.001)
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
    }

    func testMetadataRefreshPreservesPanelHoverAndDismissesOnlyItsChangedRepresentative() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.session.enterPanel(surfaceID: "left")
        let updated = WindowTitleTooltipRequest(
            chipID: "a",
            title: "패널 위에서 갱신",
            anchorVisibleRect: CGRect(x: 70, y: 10, width: 100, height: 30),
            previewTarget: fixture.capturer.requests.first?.tooltip.previewTarget,
            previewTitle: "패널 위에서 갱신"
        )
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.3)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.capturer.requests.count, 1)

        var replaced = updated
        replaced.previewTarget = WindowPreviewTarget(
            slotID: "a",
            actionWindowID: "replacement",
            cgWindowID: 200,
            pid: 100
        )
        fixture.session.refreshMetadata(replaced, surfaceID: "right")
        let unrelated = WindowTitleTooltipRequest(
            chipID: "other",
            title: "다른 카드",
            anchorVisibleRect: updated.anchorVisibleRect,
            previewTarget: replaced.previewTarget
        )
        fixture.session.refreshMetadata(unrelated, surfaceID: "left")
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.presentations.count, 2)
        fixture.session.refreshMetadata(replaced, surfaceID: "left")
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.dismissals, ["left"])
        XCTAssertEqual(fixture.holds.last, .init("left", false))
        fixture.session.refreshMetadata(updated, surfaceID: "left")
        await fixture.advance(1)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
    }

    func testRepresentativePIDAndScaleChangesStartNewCaptures() async {
        for changed in ["representative", "pid", "windowID", "scale"] {
            let fixture = fixture()
            await fixture.show("a", image: makeImage())
            fixture.enter(
                "a",
                actionID: changed == "representative" ? "replacement" : nil,
                pid: changed == "pid" ? 200 : 100,
                windowID: changed == "windowID" ? 200 : nil,
                scale: changed == "scale" ? 2 : 1
            )
            await fixture.settle()
            XCTAssertEqual(fixture.capturer.requests.count, 2, changed)
            XCTAssertEqual(fixture.dismissals, ["left"], changed)
        }
    }

    func testNilImageFallsBackOnceUntilTheCardIsLeft() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        await fixture.complete(0, image: nil)
        fixture.enter("a")
        fixture.enter("a", x: 30)
        for _ in 0..<5 { fixture.session.revalidate() }
        await fixture.advance(3)

        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(fixture.permissionReads, 1)
        XCTAssertEqual(fixture.presentations.count, 2)
        XCTAssertTrue(fixture.presentations.allSatisfy { $0.image == nil })
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.2)
        fixture.enter("a")
        await fixture.advance(0.4)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
    }

    func testDisabledAndMissingUseTextWhileDeniedWaitsForTheCompactCard() async {
        for unavailable in ["disabled", "denied", "missing"] {
            let fixture = fixture()
            fixture.enabled = unavailable != "disabled"
            fixture.permitted = unavailable != "denied"
            fixture.enter("a", hasTarget: unavailable != "missing")
            await fixture.settle()
            if unavailable == "denied" {
                XCTAssertTrue(fixture.presentations.isEmpty)
                await fixture.advance(0.4)
            }

            XCTAssertEqual(fixture.presentations.count, 1, unavailable)
            XCTAssertNil(fixture.presentations.first?.image, unavailable)
            XCTAssertTrue(fixture.capturer.requests.isEmpty, unavailable)
            XCTAssertEqual(fixture.permissionReads, unavailable == "denied" ? 1 : 0, unavailable)
        }
    }

    func testAppCardWaitsWithoutCaptureAndRemainsOpenWhileEnteringPanel() async {
        let fixture = fixture()
        fixture.enter("app", actionID: "app-music", captureAvailable: false)
        await fixture.advance(0.399)
        XCTAssertTrue(fixture.presentations.isEmpty)
        XCTAssertEqual(fixture.permissionReads, 0)
        await fixture.advance(0.001)
        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertNil(fixture.presentations.last?.image)
        fixture.session.exit(chipID: "app", surfaceID: "left")
        await fixture.advance(0.1)
        fixture.session.enterPanel(surfaceID: "left")
        await fixture.advance(2)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        XCTAssertTrue(fixture.capturer.requests.isEmpty)
        XCTAssertEqual(fixture.permissionReads, 0)
        fixture.session.exitPanel(surfaceID: "left")
        await fixture.advance(0.2)
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
    }

    func testCompactCardSwitchesToAWindowAndRejectsItsOldTarget() async {
        let fixture = fixture()
        fixture.enter("app", actionID: "app-music", captureAvailable: false)
        await fixture.advance(0.4)
        fixture.enter("window")
        await fixture.settle()
        XCTAssertEqual(fixture.capturer.ids, ["window"])
        let image = makeImage()
        await fixture.complete(0, image: image)
        XCTAssertTrue(fixture.presentations.last?.image === image)
        fixture.currentPredicate = { _ in false }
        fixture.session.revalidate()
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
    }

    func testLatePermissionDenialCannotReplaceAnotherCardsPreview() async {
        let fixture = fixture()
        var firstCheck: CheckedContinuation<Bool, Never>?
        fixture.permissionCheck = { await withCheckedContinuation { firstCheck = $0 } }
        fixture.enter("a")
        await fixture.settle()
        XCTAssertNotNil(firstCheck)
        fixture.permissionCheck = nil
        await fixture.show("b", image: makeImage())
        firstCheck?.resume(returning: false)
        await fixture.settle()

        XCTAssertEqual(fixture.presentations.map(\.request.tooltip.chipID), ["b"])
        XCTAssertNotNil(fixture.presentations.last?.image)
        XCTAssertEqual(fixture.capturer.ids, ["b"])
    }

    func testPermissionCheckCountsTowardColdDwell() async {
        for permissionDelay in [0.35, 0.8] {
            let fixture = fixture()
            var permission: CheckedContinuation<Bool, Never>?
            fixture.permissionCheck = { await withCheckedContinuation { permission = $0 } }
            fixture.enter("a")
            await fixture.advance(permissionDelay)
            XCTAssertTrue(fixture.capturer.ids.isEmpty)
            permission?.resume(returning: true)
            await fixture.settle()
            if permissionDelay < 0.4 {
                await fixture.advance(0.049)
                XCTAssertTrue(fixture.capturer.ids.isEmpty)
                await fixture.advance(0.001)
            }
            XCTAssertEqual(fixture.capturer.ids, ["a"])
        }
    }

    func testInvalidTargetBeforeDwellOrAfterCaptureCannotBePresented() async {
        for invalidatedAfterCapture in [false, true] {
            let fixture = fixture()
            fixture.enter("a")
            if invalidatedAfterCapture { await fixture.advance(0.4) }
            fixture.valid = false
            if invalidatedAfterCapture {
                await fixture.complete(0, image: makeImage())
            } else {
                await fixture.advance(0.4)
            }

            XCTAssertTrue(fixture.presentations.isEmpty)
            XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
            XCTAssertEqual(fixture.capturer.requests.count, invalidatedAfterCapture ? 1 : 0)
            XCTAssertEqual(fixture.holds.last, .init("left", false))
        }
    }

    func testDisabledDuringCaptureDiscardsImageAndDoesNotRetryPreflight() async {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        fixture.enabled = false
        fixture.session.revalidate()
        await fixture.complete(0, image: makeImage())
        for _ in 0..<5 { fixture.session.revalidate() }

        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertNil(fixture.presentations.first?.image)
        XCTAssertEqual(fixture.permissionReads, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
    }

    func testRevalidationReleasesAnInvalidDisplayedTarget() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.valid = false
        fixture.session.revalidate()

        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.dismissals, ["left"])
        XCTAssertEqual(fixture.permissionReads, 1)
        XCTAssertEqual(fixture.holds.last, .init("left", false))
    }

    func testRepeatedOutsideReportsDoNotExtendTheTwoHundredMillisecondDeadline() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.1)
        fixture.session.exitPanel(surfaceID: "left")
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.099)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        await fixture.advance(0.001)

        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.dismissals, ["left"])
        XCTAssertEqual(fixture.holds, [.init("left", true), .init("left", false)])
    }

    func testDisablingDuringWarmExitKeepsTheOriginalDismissDeadline() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.1)
        fixture.enabled = false
        fixture.session.revalidate()
        await fixture.advance(0.099)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        await fixture.advance(0.001)

        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.holds.last, .init("left", false))
        XCTAssertEqual(fixture.dismissals, ["left"])
    }

    func testEnteringPanelCancelsExitAndIgnoresLateCardExit() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.199)
        fixture.session.enterPanel(surfaceID: "left")
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(1)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        XCTAssertTrue(fixture.dismissals.isEmpty)
        fixture.session.exitPanel(surfaceID: "left")
        await fixture.advance(0.2)
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
    }

    func testLeavingAndReenteringWarmCardCancelsOldExitWithoutRecapture() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.199)
        fixture.enter("a")
        await fixture.advance(0.1)

        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertTrue(fixture.dismissals.isEmpty)
    }

    func testSurfaceTransferCleansPendingOwnerAndIgnoresStaleSurfaceEvents() async {
        let fixture = fixture()
        fixture.enter("a", surface: "left")
        await fixture.advance(0.2)
        fixture.enter("b", surface: "right")
        XCTAssertEqual(fixture.dismissals, ["left"])
        XCTAssertEqual(fixture.holds, [.init("left", true), .init("left", false), .init("right", true)])
        fixture.session.exit(chipID: "a", surfaceID: "left")
        fixture.session.exitPanel(surfaceID: "left")
        fixture.session.enterPanel(surfaceID: "left")
        fixture.session.dismiss(surfaceID: "left")
        await fixture.advance(0.4)

        XCTAssertEqual(fixture.capturer.ids, ["b"])
        XCTAssertTrue(fixture.session.isActive(surfaceID: "right"))
        fixture.session.dismiss(surfaceID: "right")
        XCTAssertEqual(fixture.holds.last, .init("right", false))
    }

    func testDismissReleasesTheSessionImageImmediately() async {
        let fixture = fixture()
        var image: CGImage? = makeImage()
        let retainedImage = { [weak image] in image }
        await fixture.show("a", image: image)
        image = nil
        fixture.presentations.removeAll()
        XCTAssertNotNil(retainedImage())
        fixture.session.dismiss()

        XCTAssertNil(retainedImage())
        XCTAssertEqual(fixture.holds.last, .init("left", false))
    }

    func testPresentationAndHoldCallbacksMayDismissWithoutResurrectingTheSession() async {
        let fromPresentation = fixture()
        fromPresentation.onPresentation = { [weak fromPresentation] in fromPresentation?.session.dismiss() }
        await fromPresentation.show("a", image: makeImage())
        XCTAssertFalse(fromPresentation.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fromPresentation.holds.last, .init("left", false))

        let fromHold = fixture()
        fromHold.onHold = { [weak fromHold] active in
            if active { fromHold?.session.dismiss() }
        }
        fromHold.enter("a")
        await fromHold.advance(1)
        XCTAssertFalse(fromHold.session.isActive(surfaceID: "left"))
        XCTAssertTrue(fromHold.capturer.requests.isEmpty)
        XCTAssertTrue(fromHold.presentations.isEmpty)
        XCTAssertEqual(fromHold.holds, [.init("left", true), .init("left", false)])
    }

    func testRefreshAndLiveDeadlinesIncludeTimeSpentLoadingTheFirstImage() async throws {
        let fixture = fixture()
        fixture.enter("a")
        await fixture.advance(0.4)
        await fixture.advance(0.25)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertTrue(fixture.presentations.isEmpty)
        await fixture.complete(0, image: makeImage())
        let source = try XCTUnwrap(fixture.capturer.sources.first)

        await fixture.advance(0.149)
        XCTAssertEqual(fixture.capturer.requests.count, 1)
        XCTAssertEqual(source.liveStarts, 0)
        await fixture.advance(0.001)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        let refresh = makeImage()
        await fixture.complete(1, image: refresh)
        XCTAssertTrue(fixture.presentations.last?.image === refresh)
        await fixture.advance(0.599)
        XCTAssertEqual(source.liveStarts, 0)
        await fixture.advance(0.001)
        XCTAssertEqual(source.liveStarts, 1)
        let live = makeImage()
        source.yield(live)
        await fixture.settle()

        XCTAssertTrue(fixture.presentations.last?.image === live)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(fixture.capturer.sources.count, 1)
        XCTAssertEqual(fixture.permissionReads, 1)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testSlowRefreshDefersLiveWithoutRestartingItsDeadline() async throws {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        let source = try XCTUnwrap(fixture.capturer.sources.first)
        await fixture.advance(0.4)
        await fixture.advance(2)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(source.liveStarts, 0)

        let refresh = makeImage()
        await fixture.complete(1, image: refresh)
        XCTAssertTrue(fixture.presentations.last?.image === refresh)
        XCTAssertEqual(source.liveStarts, 1)
        await fixture.advance(10)
        XCTAssertEqual(source.liveStarts, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(fixture.capturer.sources.count, 1)
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testLateFirstImageStartsTheStageAlreadyDueAtCompletion() async throws {
        for startsLive in [false, true] {
            let fixture = fixture()
            fixture.enter("a")
            await fixture.advance(0.4)
            let source = try XCTUnwrap(fixture.capturer.sources.first)
            await fixture.advance(startsLive ? 1.1 : 0.5)
            XCTAssertEqual(fixture.capturer.ids, ["a"])
            XCTAssertTrue(fixture.presentations.isEmpty)
            XCTAssertEqual(source.liveStarts, 0)

            let first = makeImage()
            await fixture.complete(0, image: first)
            XCTAssertTrue(fixture.presentations.last?.image === first)
            XCTAssertEqual(fixture.capturer.ids, startsLive ? ["a"] : ["a", "a"])
            XCTAssertEqual(source.liveStarts, startsLive ? 1 : 0)
            XCTAssertEqual(fixture.capturer.maximumActive, 1)
        }
    }

    func testWarmCardSwitchUsesNewEntryTimeForRefreshAndLive() async throws {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        fixture.enter("b")
        await fixture.settle()
        XCTAssertEqual(fixture.capturer.ids, ["a", "b"])
        let source = try XCTUnwrap(fixture.capturer.sources.last)
        await fixture.advance(0.6)
        await fixture.complete(1, image: makeImage())

        await fixture.advance(0.199)
        XCTAssertEqual(fixture.capturer.ids, ["a", "b"])
        await fixture.advance(0.001)
        XCTAssertEqual(fixture.capturer.ids, ["a", "b", "b"])
        await fixture.complete(2, image: makeImage())
        await fixture.advance(0.599)
        XCTAssertEqual(source.liveStarts, 0)
        await fixture.advance(0.001)
        XCTAssertEqual(source.liveStarts, 1)
    }

    func testUnplaceablePanelFallsBackOnceWithoutRefreshOrLiveCapture() async throws {
        let fixture = fixture()
        fixture.onPresentation = { [weak fixture] in
            guard let fixture, let presentation = fixture.presentations.last,
                let target = presentation.request.tooltip.previewTarget
            else { return }
            fixture.session.fallbackIfCurrent(surfaceID: presentation.request.surfaceID, target: target)
        }
        await fixture.show("a", image: makeImage())
        let source = try XCTUnwrap(fixture.capturer.sources.first)
        await fixture.advance(5)

        XCTAssertEqual(fixture.presentations.map { $0.image != nil }, [true, false])
        XCTAssertEqual(fixture.capturer.ids, ["a"])
        XCTAssertEqual(source.liveStarts, 0)
        XCTAssertEqual(source.closeCalls, 1)
        fixture.enter("a")
        fixture.session.exit(chipID: "a", surfaceID: "left")
        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
    }

    func testReturningToCardAfterRefreshDeadlineDuringExitCapturesOnce() async {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        await fixture.advance(0.35)
        fixture.session.exit(chipID: "a", surfaceID: "left")
        await fixture.advance(0.06)
        XCTAssertEqual(fixture.capturer.ids, ["a"])
        fixture.enter("a")
        await fixture.settle()
        XCTAssertEqual(fixture.capturer.ids, ["a", "a"])
    }

    func testLiveDeadlineDuringExitStartsOnlyOnPanelReentry() async throws {
        for returns in [false, true] {
            let fixture = fixture()
            await fixture.show("a", image: makeImage())
            await fixture.advance(0.4)
            await fixture.complete(1, image: makeImage())
            let source = try XCTUnwrap(fixture.capturer.sources.first)
            await fixture.advance(0.55)
            fixture.session.exit(chipID: "a", surfaceID: "left")
            await fixture.advance(0.06)
            XCTAssertEqual(source.liveStarts, 0)
            if returns { fixture.session.enterPanel(surfaceID: "left") }
            await fixture.advance(0.2)
            XCTAssertEqual(source.liveStarts, returns ? 1 : 0)
            XCTAssertEqual(fixture.session.isActive(surfaceID: "left"), returns)
        }
    }

    func testMetadataUpdatesPreserveRefreshAndLiveDeadlinesAndUseCurrentAnchor() async throws {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        let source = try XCTUnwrap(fixture.capturer.sources.first)
        await fixture.advance(0.25)
        fixture.enter("a", x: 30, title: "단발 갱신 전")
        await fixture.advance(0.15)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        fixture.enter("a", x: 60, title: "단발 갱신 중")
        await fixture.complete(1, image: makeImage())
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.anchorVisibleRect.minX, 60)
        await fixture.advance(0.25)
        fixture.enter("a", x: 90, title: "라이브 전")
        await fixture.advance(0.35)
        XCTAssertEqual(source.liveStarts, 1)
        fixture.enter("a", x: 120, title: "라이브 중")
        let liveImage = makeImage()
        source.yield(liveImage)
        await fixture.settle()

        XCTAssertEqual(fixture.presentations.last?.request.tooltip.anchorVisibleRect.minX, 120)
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.title, "라이브 중")
        XCTAssertTrue(fixture.presentations.last?.image === liveImage)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(fixture.capturer.sources.count, 1)
        XCTAssertTrue(fixture.dismissals.isEmpty)
    }

    func testUnavailableSourceFallsBackOnceWithoutImageOrLiveWork() async {
        let fixture = fixture()
        fixture.capturer.canMakeSource = false
        fixture.enter("a")
        await fixture.advance(0.4)
        fixture.enter("a")
        fixture.session.revalidate()
        await fixture.advance(10)

        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertNil(fixture.presentations.first?.image)
        XCTAssertTrue(fixture.capturer.requests.isEmpty)
        XCTAssertTrue(fixture.capturer.sources.isEmpty)
        XCTAssertEqual(fixture.permissionReads, 1)
    }

    func testRefreshFailureClosesSourceReleasesImageAndCancelsLiveDeadline() async throws {
        let fixture = fixture()
        var image: CGImage? = makeImage()
        let retainedImage = { [weak image] in image }
        await fixture.show("a", image: image)
        let source = try XCTUnwrap(fixture.capturer.sources.first)
        image = nil
        fixture.presentations.removeAll()
        await fixture.advance(0.4)
        fixture.permitted = false
        await fixture.complete(1, image: nil)
        XCTAssertNil(retainedImage())
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertNil(fixture.presentations.first?.image)
        fixture.enter("a")
        fixture.session.revalidate()
        await fixture.advance(10)

        XCTAssertEqual(source.liveStarts, 0)
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(fixture.permissionReads, 1)
    }

    func testLiveTerminationClearsLastFrameAndDoesNotRetryWhileHovered() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        var live: CGImage? = makeImage()
        let retainedImage = { [weak live] in live }
        source.yield(try XCTUnwrap(live))
        await fixture.settle()
        fixture.presentations.removeAll()
        live = nil
        fixture.permitted = false
        source.finish()
        await fixture.settle()

        XCTAssertNil(retainedImage())
        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertNil(fixture.presentations.first?.image)
        XCTAssertEqual(fixture.presentations.first?.validation, .required)
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertTrue(fixture.session.isActive(surfaceID: "left"))
        fixture.enter("a")
        fixture.session.revalidate()
        source.yield(makeImage())
        await fixture.advance(10)
        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(source.liveStarts, 1)
        XCTAssertEqual(fixture.permissionReads, 1)
    }

    func testLiveTerminationDiscardsBufferedFramesBeforeTheyCanBePresented() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        fixture.presentations.removeAll()
        // 소비자가 재개되기 전 같은 액터 차례에 두 장을 넣어 대기 프레임과 버퍼 프레임을 모두 남김.
        source.yield(makeImage())
        source.yield(makeImage())
        source.finish()
        await fixture.settle()

        XCTAssertEqual(fixture.presentations.count, 1)
        XCTAssertTrue(fixture.presentations.allSatisfy { $0.image == nil })
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(fixture.permissionReads, 1)
    }

    func testDisablingLiveClosesSourceAndRejectsLateFrames() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        fixture.enabled = false
        fixture.session.revalidate()
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertNil(fixture.presentations.last?.image)
        let count = fixture.presentations.count
        source.yield(makeImage())
        await fixture.settle()
        fixture.enabled = true
        fixture.enter("a")
        await fixture.advance(10)

        XCTAssertEqual(fixture.presentations.count, count)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
        XCTAssertEqual(source.liveStarts, 1)
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertEqual(fixture.permissionReads, 1)
    }

    func testInvalidLiveTargetDismissesAndRejectsLateFrames() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        fixture.valid = false
        fixture.session.revalidate()
        let count = fixture.presentations.count
        source.yield(makeImage())
        await fixture.advance(10)

        XCTAssertFalse(fixture.session.isActive(surfaceID: "left"))
        XCTAssertEqual(fixture.presentations.count, count)
        XCTAssertEqual(fixture.dismissals, ["left"])
        XCTAssertEqual(fixture.holds.last, .init("left", false))
        XCTAssertEqual(source.closeCalls, 1)
        XCTAssertEqual(fixture.capturer.requests.count, 2)
    }

    func testEachLiveFrameChecksItsTargetBeforePresentation() async throws {
        let fixture = fixture()
        let source = try await fixture.showLive("a", image: makeImage())
        XCTAssertEqual(fixture.presentations.map(\.validation), [.required, .required])
        var checks = 0
        fixture.currentPredicate = { _ in
            checks += 1
            return checks == 1
        }
        source.yield(makeImage())
        await fixture.settle()
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(fixture.presentations.last?.validation, .verified)

        source.yield(makeImage())
        await fixture.settle()
        XCTAssertEqual(checks, 2)
        XCTAssertEqual(fixture.presentations.count, 3)
        XCTAssertEqual(fixture.dismissals, ["left"])
        XCTAssertEqual(source.closeCalls, 1)
    }

    func testDismissDuringRefreshClosesSourceButWaitsForItsLateResultBeforeNextCapture() async throws {
        let fixture = fixture()
        await fixture.show("a", image: makeImage())
        let oldSource = try XCTUnwrap(fixture.capturer.sources.first)
        await fixture.advance(0.4)
        fixture.session.dismiss()
        fixture.enter("b")
        await fixture.advance(4)
        XCTAssertEqual(oldSource.closeCalls, 1)
        XCTAssertEqual(oldSource.liveStarts, 0)
        XCTAssertEqual(fixture.capturer.ids, ["a", "a"])
        await fixture.complete(1, image: makeImage())
        XCTAssertEqual(fixture.presentations.map(\.request.tooltip.chipID), ["a"])
        XCTAssertEqual(fixture.capturer.ids, ["a", "a", "b"])
        await fixture.complete(2, image: makeImage())

        XCTAssertEqual(fixture.presentations.map(\.request.tooltip.chipID), ["a", "b"])
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
        XCTAssertEqual(oldSource.liveStarts, 0)
        XCTAssertEqual(oldSource.closeCalls, 1)
    }

    func testRapidLiveCardChangesClosePreviousSourceAndOnlyStartLatestCard() async throws {
        let fixture = fixture()
        let oldSource = try await fixture.showLive("a", image: makeImage())
        fixture.enter("b")
        fixture.enter("c")
        oldSource.yield(makeImage())
        await fixture.settle()

        XCTAssertEqual(oldSource.closeCalls, 1)
        XCTAssertEqual(fixture.capturer.sources.map(\.request.tooltip.chipID), ["a", "c"])
        XCTAssertEqual(fixture.capturer.ids, ["a", "a", "c"])
        XCTAssertEqual(fixture.presentations.map(\.request.tooltip.chipID), ["a", "a"])
        await fixture.complete(2, image: makeImage())
        XCTAssertEqual(fixture.presentations.last?.request.tooltip.chipID, "c")
        XCTAssertEqual(fixture.capturer.maximumActive, 1)
    }

    func testDismissReleasesLiveImageAndSourceAfterCancelledIterationFinishes() async throws {
        let fixture = fixture()
        var image: CGImage? = makeImage()
        let retainedImage = { [weak image] in image }
        var source: ControlledSource? = try await fixture.showLive("a", image: image)
        let retainedSource = { [weak source] in source }
        source = nil
        image = nil
        fixture.capturer.sources.removeAll()
        fixture.presentations.removeAll()
        XCTAssertNotNil(retainedImage())
        XCTAssertNotNil(retainedSource())
        fixture.session.dismiss()
        XCTAssertEqual(retainedSource()?.closeCalls, 1)
        await fixture.settle()

        XCTAssertNil(retainedImage())
        XCTAssertNil(retainedSource())
        XCTAssertEqual(fixture.holds.last, .init("left", false))
    }

    /// 각 테스트의 중단된 continuation도 해제해 다음 사례에 작업이 남지 않도록 정리.
    private func fixture() -> Fixture {
        let fixture = Fixture()
        addTeardownBlock { await fixture.cleanUp() }
        return fixture
    }

    private func makeImage() -> CGImage {
        CGContext(
            data: nil,
            width: 8,
            height: 5,
            bitsPerComponent: 8,
            bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!.makeImage()!
    }

    private struct Hold: Equatable {
        let surfaceID: String
        let active: Bool

        init(_ surfaceID: String, _ active: Bool) {
            self.surfaceID = surfaceID
            self.active = active
        }
    }

    private struct Presentation {
        let request: WindowPreviewSession.Request
        let image: CGImage?
        let validation: WindowPreviewSession.TargetValidation
    }

    @MainActor
    private final class Fixture {
        let clock = ManualClock()
        let capturer = ControlledCapture()
        var enabled = true
        var permitted = true
        var valid = true
        var permissionReads = 0
        var permissionCheck: (@MainActor () async -> Bool)?
        var presentations: [Presentation] = []
        var dismissals: [String] = []
        var holds: [Hold] = []
        var onPresentation: (() -> Void)?
        var onHold: ((Bool) -> Void)?
        var groupTargets: [WindowPreviewTarget] = []
        var memberValid = true
        var currentPredicate: ((WindowPreviewSession.Request) -> Bool)?

        lazy var session = WindowPreviewSession(
            isEnabled: { [weak self] in self?.enabled == true },
            isPermitted: { [weak self] in
                self?.permissionReads += 1
                if let check = self?.permissionCheck { return await check() }
                return self?.permitted == true
            },
            isCurrent: { [weak self] request in
                self?.valid == true && (self?.currentPredicate?(request) ?? true)
            },
            groupTargets: { [weak self] _ in self?.groupTargets ?? [] },
            isMemberCurrent: { [weak self] _ in self?.memberValid == true },
            makeSource: { [capturer] request in capturer.makeSource(request) },
            onPresent: { [weak self] request, image, validation in
                self?.presentations.append(Presentation(request: request, image: image, validation: validation))
                self?.onPresentation?()
            },
            onDismiss: { [weak self] in self?.dismissals.append($0) },
            onHoldChanged: { [weak self] surface, active in
                self?.holds.append(Hold(surface, active))
                self?.onHold?(active)
            },
            now: { [clock] in clock.elapsed },
            sleep: { [clock] interval in try await clock.sleep(interval) }
        )

        func enter(
            _ id: String,
            surface: String = "left",
            x: CGFloat = 0,
            title: String? = nil,
            actionID: String? = nil,
            pid: Int32 = 100,
            windowID: CGWindowID? = nil,
            scale: CGFloat = 1,
            hasTarget: Bool = true,
            captureAvailable: Bool = true,
            isMinimizedOrHidden: Bool = false
        ) {
            let target = WindowPreviewTarget(
                slotID: id,
                actionWindowID: actionID ?? id,
                cgWindowID: captureAvailable ? windowID ?? CGWindowID(id.utf8.first!) : nil,
                pid: pid
            )
            session.enter(
                WindowTitleTooltipRequest(
                    chipID: id,
                    title: title ?? id,
                    anchorVisibleRect: CGRect(x: x, y: 10, width: 100, height: 30),
                    previewTarget: hasTarget ? target : nil,
                    previewTitle: title ?? id,
                    isMinimizedOrHidden: isMinimizedOrHidden
                ),
                surfaceID: surface,
                scale: scale
            )
        }

        func advance(_ interval: TimeInterval) async {
            await settle()
            clock.advance(interval)
            await settle()
        }

        func groupRequest(_ ids: [String]) -> WindowTitleTooltipRequest {
            groupTargets = ids.map {
                WindowPreviewTarget(slotID: $0, actionWindowID: $0, cgWindowID: UInt32($0.utf8.first!), pid: 100)
            }
            return WindowTitleTooltipRequest(
                chipID: ids[0],
                title: ids[0],
                anchorVisibleRect: CGRect(x: 0, y: 10, width: 100, height: 30),
                previewTarget: groupTargets[0],
                groupMembers: zip(ids, groupTargets).map { .init(target: $1, title: $0) }
            )
        }

        func complete(_ index: Int, image: CGImage?) async {
            capturer.complete(index, image: image)
            await settle()
        }

        func show(_ id: String, image: CGImage?) async {
            enter(id)
            await advance(0.4)
            await complete(capturer.requests.count - 1, image: image)
        }

        func showLive(_ id: String, image: CGImage?) async throws -> ControlledSource {
            await show(id, image: image)
            await advance(0.4)
            await complete(capturer.requests.count - 1, image: image)
            await advance(0.6)
            let source = try XCTUnwrap(capturer.sources.last)
            XCTAssertEqual(source.liveStarts, 1)
            return source
        }

        /// 가상 시계의 continuation을 처리할 메인 액터 차례만 양보. 실제 시간 대기 없음.
        func settle() async {
            for _ in 0..<20 { await Task.yield() }
        }

        func cleanUp() async {
            onPresentation = nil
            onHold = nil
            session.dismiss()
            for _ in 0..<3 {
                clock.finishAll()
                capturer.finishAll()
                await settle()
            }
        }
    }

    /// 취소를 일부러 무시해 오래된 타이머 콜백에도 세대·취소 검사가 적용되는지 확인.
    @MainActor
    private final class ManualClock {
        private struct Waiter {
            let deadline: Int64
            let continuation: CheckedContinuation<Void, Error>
        }

        private var now: Int64 = 0
        private var waiters: [Waiter] = []

        var elapsed: TimeInterval { TimeInterval(now) / 1_000_000_000 }

        func sleep(_ interval: TimeInterval) async throws {
            try await withCheckedThrowingContinuation { continuation in
                waiters.append(
                    Waiter(
                        deadline: now + Int64((interval * 1_000_000_000).rounded()),
                        continuation: continuation
                    )
                )
            }
        }

        func advance(_ interval: TimeInterval) {
            now += Int64((interval * 1_000_000_000).rounded())
            let elapsed = waiters.filter { $0.deadline <= now }
            waiters.removeAll { $0.deadline <= now }
            for waiter in elapsed { waiter.continuation.resume() }
        }

        func finishAll() {
            let pending = waiters
            waiters.removeAll()
            for waiter in pending { waiter.continuation.resume() }
        }
    }

    /// 완료 시점을 테스트가 직접 결정하는 캡처. 취소된 작업도 완료 전까지 실행 중으로 계산.
    @MainActor
    private final class ControlledCapture {
        private(set) var requests: [WindowPreviewSession.Request] = []
        var sources: [ControlledSource] = []
        var canMakeSource = true
        private var continuations: [Int: CheckedContinuation<CGImage?, Never>] = [:]
        private var active = 0
        private(set) var maximumActive = 0
        private(set) var cancelledAtCompletion: [Bool] = []

        var ids: [String] { requests.map(\.tooltip.chipID) }

        func makeSource(_ request: WindowPreviewSession.Request) -> ControlledSource? {
            guard canMakeSource else { return nil }
            let source = ControlledSource(request: request, capturer: self)
            sources.append(source)
            return source
        }

        func image(_ request: WindowPreviewSession.Request) async -> CGImage? {
            let index = requests.count
            requests.append(request)
            active += 1
            maximumActive = max(maximumActive, active)
            let image = await withCheckedContinuation { continuation in continuations[index] = continuation }
            active -= 1
            cancelledAtCompletion.append(Task.isCancelled)
            return image
        }

        func complete(_ index: Int, image: CGImage?) {
            guard let continuation = continuations.removeValue(forKey: index) else {
                XCTFail("캡처 \(index)가 시작되지 않았거나 이미 완료됨")
                return
            }
            continuation.resume(returning: image)
        }

        func finishAll() {
            for source in sources { source.finish() }
            let pending = continuations.values
            continuations.removeAll()
            for continuation in pending { continuation.resume(returning: nil) }
        }
    }

    /// close 후에도 단발 완료와 프레임 전달을 시도해 세션의 늦은 결과 차단을 검증.
    @MainActor
    private final class ControlledSource: WindowPreviewSource {
        let request: WindowPreviewSession.Request
        var canPresentLiveFrame = true
        private unowned let capturer: ControlledCapture
        private var frames: AsyncStream<CGImage>.Continuation?
        private(set) var liveStarts = 0
        private(set) var closeCalls = 0

        init(request: WindowPreviewSession.Request, capturer: ControlledCapture) {
            self.request = request
            self.capturer = capturer
        }

        func image() async -> CGImage? { await capturer.image(request) }

        func liveFrames() -> AsyncStream<CGImage> {
            liveStarts += 1
            return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { frames = $0 }
        }

        func yield(_ image: CGImage) { frames?.yield(image) }

        func finish() {
            canPresentLiveFrame = false
            frames?.finish()
        }

        func close() {
            canPresentLiveFrame = false
            closeCalls += 1
        }
    }
}
