import ApplicationServices
import Combine
import CoreGraphics
import XCTest

/// 화면 간 이동에서만 창의 소속 화면 변경을 게시하고, 최소화·숨김 창은 마지막 화면 유지.
/// AX 조회를 건너뛴 프로세스도 5초 주기의 CG 경계 조회로 화면 변경 반영.
@MainActor
final class AppTrackerDisplayAttributionTests: XCTestCase {
    private let pid: pid_t = 5151
    private let cgWindow: CGWindowID = 91

    private let frameOnA = CGRect(x: 100, y: 100, width: 500, height: 400)
    private let frameOnAMoved = CGRect(x: 300, y: 150, width: 500, height: 400)
    private let frameOnB = CGRect(x: 1200, y: 100, width: 500, height: 400)

    private let tableAB = WindowDisplayAttribution.Table(
        displays: [
            .init(uuid: "A", cgFrame: CGRect(x: 0, y: 0, width: 1000, height: 800)),
            .init(uuid: "B", cgFrame: CGRect(x: 1000, y: 0, width: 1000, height: 800)),
        ],
        primaryUUID: "A"
    )

    func testMovingAcrossDisplaysChangesTheSignatureAndPublishes() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindow)")]?.displayUUID, "A")

        let changed = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnB, isMinimized: false)],
            readOutcome: .success(count: 1)
        )

        XCTAssertTrue(changed, "다른 화면으로 이동하면 변경을 감지해 새 위치를 게시해야 한다")
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindow)")]?.displayUUID, "B")
    }

    func testMovingWithinOneDisplayIsNotAChange() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        tracker.rebuildSnapshotForTesting()
        let before = tracker.snapshot

        let changed = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnAMoved, isMinimized: false)],
            readOutcome: .success(count: 1)
        )

        XCTAssertFalse(changed, "같은 화면 안에서 좌표만 바뀌면 스냅샷을 다시 만들지 않는다")
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertEqual(tracker.snapshot, before)
    }

    func testTrackedWindowVisibilityChangesEvenWhenTheInventoryStaysTheSame() {
        let tracker = makeTracker()
        let unrelated: CGWindowID = 999
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [cgWindow])
        let initial = tracker.snapshot
        var changes = 0
        let subscription = tracker.trackedWindowVisibilityDidChange.sink { changes += 1 }
        defer { subscription.cancel() }

        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [cgWindow, unrelated])
        XCTAssertEqual(changes, 0)
        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [unrelated])
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(tracker.snapshot, initial)

        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [unrelated])
        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [])
        XCTAssertEqual(changes, 1)
        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [cgWindow])
        XCTAssertEqual(changes, 2)
        XCTAssertEqual(tracker.snapshot, initial)
    }

    func testMinimizedSeatKeepsItsLastVisibleDisplay() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A", isMinimized: true))

        // AX에서 다른 화면의 좌표를 읽어도 최소화된 창의 소속 화면 유지.
        let changed = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnB, isMinimized: true)],
            readOutcome: .success(count: 1)
        )
        XCTAssertFalse(changed)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")

        // 주기적인 CG 경계 조회에서도 최소화된 창의 소속 화면 유지.
        let cgChanged = tracker.refreshDisplayAttributionFromCGForTesting(
            cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnB])
        )
        XCTAssertFalse(cgChanged)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
    }

    func testHiddenAppKeepsItsLastVisibleDisplay() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A", isHidden: true))

        let changed = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnB, isMinimized: false)],
            readOutcome: .success(count: 1)
        )
        XCTAssertFalse(changed)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
    }

    func testPeriodicCGPassMovesVisibleSeatsWithoutAnAXRead() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))

        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnAMoved])
            )
        )
        // 첫 조회는 이동 후보만 기록하고 두 번째 조회에서 같은 화면이 확인되면 반영.
        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnB])
            )
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertTrue(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnB])
            )
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")
        // 소속 화면만 변경. frameKey와 seatsAtFrame이 참조하는 AX 경계 유지.
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.bounds, frameOnA)
    }

    /// AX 최소화 상태보다 먼저 이동하는 애니메이션의 CG 좌표로 소속 화면을 바꾸지 않음.
    /// 시스템 Dock이 있는 화면으로 최소화 창의 소속이 잘못 고정되는 현상 방지.
    func testATickDuringTheMinimizeAnimationDoesNotMoveTheSeat() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        let midAnimation = CGRect(x: 1400, y: 500, width: 120, height: 90)

        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: midAnimation])
            )
        )
        _ = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnA, isMinimized: true)],
            readOutcome: .success(count: 1)
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")

        // 복원 후 다시 읽은 전환 좌표는 이전 후보를 계승하지 않고 첫 조회로 처리.
        _ = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnA, isMinimized: false)],
            readOutcome: .success(count: 1)
        )
        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnA])
            )
        )
        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: midAnimation])
            )
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
    }

    func testUnknownCGBoundsLeaveTheKeyAlone() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: cgSnapshot()))
        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(
                cgSnapshot: cgSnapshot(bounds: [cgWindow: CGRect(x: 9000, y: 9000, width: 10, height: 10)])
            )
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
    }

    func testMissingBoundsOrFailedCaptureRestartCGConfirmation() {
        let moved = cgSnapshot(bounds: [cgWindow: frameOnB])
        for gap in [cgSnapshot(), .failed] {
            let tracker = makeTracker()
            tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
            XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
            XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: gap))
            XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
            XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
            XCTAssertTrue(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
            XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")
        }
    }

    func testPeriodicCGPassPicksUpRecoveredDisplayWithoutAnotherNotification() {
        let box = TableBox(.init(displays: [tableAB.displays[0]], primaryUUID: "A"))
        let tracker = makeTracker(tableProvider: { box.table })
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        let moved = cgSnapshot(bounds: [cgWindow: frameOnB])
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))

        box.table = tableAB
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertTrue(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")
    }

    func testDisplayLayoutChangeRestartsCGConfirmation() {
        let box = TableBox(tableAB)
        let tracker = makeTracker(tableProvider: { box.table })
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        let moved = cgSnapshot(bounds: [cgWindow: frameOnB])
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))

        // 같은 UUID라도 화면 경계가 달라지면 이전 좌표계의 후보를 사용하지 않음.
        box.table = WindowDisplayAttribution.Table(
            displays: [
                .init(uuid: "A", cgFrame: CGRect(x: 0, y: 0, width: 1100, height: 800)),
                .init(uuid: "B", cgFrame: CGRect(x: 1100, y: 0, width: 1000, height: 800)),
            ],
            primaryUUID: "A"
        )
        tracker.screenParametersChangedForTesting()
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertTrue(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
    }

    func testStopClearsPendingCGDisplayChanges() {
        let tracker = makeTracker()
        let moved = cgSnapshot(bounds: [cgWindow: frameOnB])
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
        tracker.stop()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        XCTAssertFalse(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertTrue(tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: moved))
    }

    func testScreenParametersChangeReattributesFromStoredBounds() {
        let box = TableBox(tableAB)
        let tracker = makeTracker(tableProvider: { box.table })
        // 화면 목록 변경 직후처럼 저장 경계는 B에 있고 소속 키만 A인 상태 재현.
        tracker.installFixtureForTesting(makeApp(bounds: frameOnB, displayUUID: "A"))
        tracker.rebuildSnapshotForTesting()

        // 기존 B 영역을 C 화면으로 교체.
        box.table = WindowDisplayAttribution.Table(
            displays: [
                .init(uuid: "A", cgFrame: CGRect(x: 0, y: 0, width: 1000, height: 800)),
                .init(uuid: "C", cgFrame: CGRect(x: 1000, y: 0, width: 1000, height: 800)),
            ],
            primaryUUID: "A"
        )
        tracker.screenParametersChangedForTesting()

        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "C")
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindow)")]?.displayUUID, "C")
    }

    func testNewSeatTakesItsDisplayFromTheAXFrame() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(
            AppEntry(
                pid: pid,
                bundleIdentifier: "com.example.fixture",
                appName: "Fixture",
                activationPolicy: .regular,
                executablePath: "/Applications/Fixture.app",
                windowsByID: [:],
                windowOrder: [],
                isHidden: false
            )
        )
        let changed = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnB, isMinimized: false)],
            readOutcome: .success(count: 1)
        )
        XCTAssertTrue(changed)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")
    }

    /// 화면 이동을 즉시 게시하고 보호 기간에는 오래된 AX·CG 좌표 무시. 롤백에는 보호 기간 미적용.
    func testNoteWindowMovedPublishesAndHoldsAgainstStaleReads() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        tracker.rebuildSnapshotForTesting()

        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "B"))
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindow)")]?.displayUUID, "B")

        // 보호 기간에는 AX·CG에서 A를 읽어도 이동한 화면 B 유지.
        let changed = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: Date(),
            eligible: [makeSnapshot(bounds: frameOnA, isMinimized: false)],
            readOutcome: .success(count: 1)
        )
        XCTAssertFalse(changed)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")
        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnA]))
        )

        // 보호 기간이 지나면 실제로 읽은 화면 A로 보정.
        let later = Date().addingTimeInterval(AppTracker.displayMoveHold + 1)
        let corrected = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: later,
            eligible: [makeSnapshot(bounds: frameOnA, isMinimized: false)],
            readOutcome: .success(count: 1)
        )
        XCTAssertTrue(corrected)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")

        // hold가 없는 롤백은 즉시 반영하고 후속 화면 판정 허용.
        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "B"))
        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "A", hold: .none))
        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnB]))
        )
        XCTAssertTrue(
            tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnB]))
        )
        XCTAssertFalse(tracker.noteWindowMoved(pid: pid, cgWindowID: 999, displayUUID: "B"), "추적하지 않는 창의 이동은 무시한다")
    }

    /// AX 핸들을 얻지 못한 창은 드래그한 대상 화면에 고정하고 오래된 CG 좌표·화면 목록 재계산 무시.
    /// AX에서 보이는 창의 경계를 다시 읽으면 고정을 풀고 실제 화면 반영.
    func testUntilVisibleHoldSurvivesCGAndStaleReadsUntilAXShowsTheWindow() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))
        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "B", hold: .untilVisible))

        XCTAssertFalse(
            tracker.refreshDisplayAttributionFromCGForTesting(cgSnapshot: cgSnapshot(bounds: [cgWindow: frameOnA]))
        )
        tracker.screenParametersChangedForTesting()
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")

        // 시간이 지나도 최소화 상태면 화면 고정 유지. 최소화 플래그 변경은 별도 처리.
        let later = Date().addingTimeInterval(3600)
        _ = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cgSnapshot(),
            now: later,
            eligible: [makeSnapshot(bounds: frameOnA, isMinimized: true)],
            readOutcome: .success(count: 1)
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")

        // AX에서 보이는 창을 A에 확인하면 고정을 풀고 A로 변경.
        XCTAssertTrue(
            tracker.reconcileFixtureForTesting(
                pid: pid,
                cgSnapshot: cgSnapshot(),
                now: later,
                eligible: [makeSnapshot(bounds: frameOnA, isMinimized: false)],
                readOutcome: .success(count: 1)
            )
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUIDHoldUntil)
    }

    func testMovingOverlappingTrackedWindowPreservesBothSeatsInEitherOrder() throws {
        let other: CGWindowID = 92
        let movedToken = "tabgrp-\(pid)-s9"
        let otherToken = "tabgrp-\(pid)-s10"
        for (order, eligibleOrder) in [
            ([cgWindow, other], [cgWindow, other]),
            ([cgWindow, other], [other, cgWindow]),
            ([other, cgWindow], [cgWindow, other]),
            ([other, cgWindow], [other, cgWindow]),
        ] {
            let tracker = makeTracker()
            var original = makeApp(displayUUID: "A", token: movedToken)
            original.windowsByID[other] = WindowEntry(
                cgWindowID: other,
                token: otherToken,
                title: "Other",
                bounds: frameOnA,
                isMinimized: false,
                isFocused: false,
                everSeenVisible: true,
                displayUUID: "A"
            )
            original.windowOrder = order
            tracker.installFixtureForTesting(original)
            let cg = AppTrackerCGWindowSnapshot(
                allWindowIDs: [cgWindow, other],
                onScreenWindowIDs: [cgWindow, other],
                windowIDsByPID: [pid: [cgWindow, other]],
                alphaByWindowID: [:],
                boundsByWindowID: [cgWindow: frameOnB, other: frameOnA]
            )

            for _ in 0..<2 {
                _ = tracker.reconcileFixtureForTesting(
                    pid: pid,
                    cgSnapshot: cg,
                    now: Date(),
                    eligible: eligibleOrder.map {
                        makeSnapshot(
                            bounds: $0 == cgWindow ? frameOnB : frameOnA,
                            isMinimized: false,
                            cgWindowID: $0
                        )
                    },
                    readOutcome: .success(count: 2)
                )
                let app = try XCTUnwrap(tracker.fixtureAppForTesting(pid: pid))
                XCTAssertEqual(app.windowOrder, order)
                XCTAssertEqual(app.windowsByID.count, 2)
                XCTAssertEqual(app.windowsByID[cgWindow]?.token, movedToken)
                XCTAssertEqual(app.windowsByID[other]?.token, otherToken)
                XCTAssertEqual(app.windowsByID[cgWindow]?.displayUUID, "B")
                XCTAssertEqual(app.windowsByID[other]?.displayUUID, "A")
                tracker.rebuildSnapshotForTesting(onScreenCGIDs: [cgWindow, other])
                XCTAssertEqual(
                    StripItem.items(from: tracker.snapshot).map(\.memberWindowIDs),
                    order.map { ["cgw-\($0)"] }
                )
            }
        }
    }

    func testTearingOutTabKeepsOriginalSeatForNewlyObservedTab() throws {
        let originalToken = "tabgrp-\(pid)-s9"
        let newTab: CGWindowID = 92
        let cg = AppTrackerCGWindowSnapshot(
            allWindowIDs: [cgWindow, newTab],
            onScreenWindowIDs: [cgWindow, newTab],
            windowIDsByPID: [pid: [cgWindow, newTab]],
            alphaByWindowID: [:],
            boundsByWindowID: [cgWindow: frameOnB, newTab: frameOnA]
        )

        for order in [[cgWindow, newTab], [newTab, cgWindow]] {
            let tracker = makeTracker()
            var original = makeApp(displayUUID: "A", token: originalToken)
            original.windowsByID[cgWindow]?.formerCgIDs = [newTab]
            original.shadowTabCgIDs = [newTab]
            tracker.installFixtureForTesting(original)

            _ = tracker.reconcileFixtureForTesting(
                pid: pid,
                cgSnapshot: cg,
                now: Date(),
                eligible: order.map {
                    makeSnapshot(
                        bounds: $0 == cgWindow ? frameOnB : frameOnA,
                        isMinimized: false,
                        cgWindowID: $0
                    )
                },
                readOutcome: .success(count: 2)
            )
            let app = try XCTUnwrap(tracker.fixtureAppForTesting(pid: pid))
            let movedSeat = try XCTUnwrap(app.windowsByID[cgWindow])
            XCTAssertEqual(app.windowOrder, [newTab, cgWindow])
            XCTAssertEqual(app.windowsByID.count, 2)
            XCTAssertEqual(app.windowsByID[newTab]?.token, originalToken)
            XCTAssertNotEqual(movedSeat.token, originalToken)
            XCTAssertEqual(movedSeat.displayUUID, "B")
            XCTAssertEqual(app.windowsByID[newTab]?.displayUUID, "A")
        }
    }

    /// 화면 이동 보호 기간에는 기존 작업 식별자가 이동한 창을 계속 추적.
    /// 이전 위치에 남은 다른 탭이 식별자와 대상 화면을 가로채 작업이 중복되는 현상 방지.
    func testMoveHoldKeepsTheSeatOnTheMovedWindowInsteadOfTearingItOut() {
        let tracker = makeTracker()
        // 새 작업 번호는 s1부터 생성되므로 기존 작업은 s9를 사용해 식별자 충돌 방지.
        tracker.installFixtureForTesting(makeApp(displayUUID: "A", token: "tabgrp-\(pid)-s9"))
        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "B"))
        let other: CGWindowID = 92
        let cg = AppTrackerCGWindowSnapshot(
            allWindowIDs: [cgWindow, other],
            onScreenWindowIDs: [cgWindow, other],
            windowIDsByPID: [pid: [cgWindow, other]],
            alphaByWindowID: [:],
            boundsByWindowID: [:]
        )
        _ = tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: cg,
            now: Date(),
            eligible: [
                makeSnapshot(bounds: frameOnB, isMinimized: false),
                makeSnapshot(bounds: frameOnA, isMinimized: false, cgWindowID: other),
            ],
            readOutcome: .success(count: 2)
        )
        let app = tracker.fixtureAppForTesting(pid: pid)
        XCTAssertEqual(app?.windowsByID[cgWindow]?.token, "tabgrp-\(pid)-s9", "이동한 창은 기존 탭 그룹 토큰을 유지한다")
        XCTAssertEqual(app?.windowsByID[cgWindow]?.displayUUID, "B")
        XCTAssertNotEqual(app?.windowsByID[other]?.token, "tabgrp-\(pid)-s9", "이전 위치에 있는 다른 창은 별도 토큰을 사용한다")
        XCTAssertEqual(app?.windowsByID[other]?.displayUUID, "A")
    }

    /// AX 이동 실패 시 보이는 창은 롤백, 화면 밖 창은 대상 화면에 고정, 사라진 작업은 변경 생략.
    func testFailedMoveRollsBackOnScreenWindowsAndPinsOffScreenOnes() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(displayUUID: "A"))

        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [cgWindow])
        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "B"))
        XCTAssertEqual(
            tracker.resolveFailedWindowMove(pid: pid, cgWindowID: cgWindow, target: "B", previous: "A"),
            .rolledBack
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "A")
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUIDHoldUntil)

        tracker.rebuildSnapshotForTesting(onScreenCGIDs: [])
        XCTAssertTrue(tracker.noteWindowMoved(pid: pid, cgWindowID: cgWindow, displayUUID: "B"))
        XCTAssertEqual(
            tracker.resolveFailedWindowMove(pid: pid, cgWindowID: cgWindow, target: "B", previous: "A"),
            .pinnedToTarget
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUID, "B")
        XCTAssertEqual(
            tracker.fixtureAppForTesting(pid: pid)?.windowsByID[cgWindow]?.displayUUIDHoldUntil,
            .distantFuture
        )

        XCTAssertEqual(
            tracker.resolveFailedWindowMove(pid: pid, cgWindowID: 999, target: "B", previous: "A"),
            .seatGone
        )
    }

    /// 창 없는 앱 카드는 마지막 창의 화면을 계승하고 다른 작업표시줄로 드래그하면 소속 변경.
    func testFallbackCardRemembersLastWindowDisplayAndAcceptsANewHome() {
        let tracker = makeTracker()
        tracker.installFixtureForTesting(makeApp(bounds: frameOnB, displayUUID: "B"))
        tracker.rebuildSnapshotForTesting()

        // AX·CG 양쪽에서 창이 사라져도 앱 카드는 마지막 화면 B 유지.
        let empty = AppTrackerCGWindowSnapshot(
            allWindowIDs: [],
            onScreenWindowIDs: [],
            windowIDsByPID: [:],
            alphaByWindowID: [:]
        )
        XCTAssertTrue(
            tracker.reconcileFixtureForTesting(
                pid: pid,
                cgSnapshot: empty,
                now: Date(),
                eligible: [],
                readOutcome: .success(count: 0)
            )
        )
        tracker.rebuildSnapshotForTesting()
        let fallbackID = WindowID(rawValue: "app-com.example.fixture")
        XCTAssertEqual(tracker.snapshot.windows[fallbackID]?.displayUUID, "B")

        tracker.noteNoWindowHome(bundleID: "com.example.fixture", displayUUID: "A")
        XCTAssertEqual(tracker.snapshot.windows[fallbackID]?.displayUUID, "A")
        tracker.noteNoWindowHome(bundleID: "com.other", displayUUID: "B")
        XCTAssertEqual(tracker.snapshot.windows[fallbackID]?.displayUUID, "A", "다른 앱의 소속 화면은 그대로 유지한다")
    }

    // MARK: - 테스트 데이터

    private final class TableBox {
        var table: WindowDisplayAttribution.Table
        init(_ table: WindowDisplayAttribution.Table) { self.table = table }
    }

    private func makeTracker(
        tableProvider: (@MainActor () -> WindowDisplayAttribution.Table)? = nil
    ) -> AppTracker {
        let table = tableAB
        return AppTracker(
            reader: DisplayAttributionNoopReader(),
            processProvider: DisplayAttributionFixedProcessProvider(),
            eventAXAsyncEnabled: true,
            displayTableProvider: tableProvider ?? { table }
        )
    }

    private func cgSnapshot(bounds: [CGWindowID: CGRect] = [:]) -> AppTrackerCGWindowSnapshot {
        AppTrackerCGWindowSnapshot(
            allWindowIDs: [cgWindow],
            onScreenWindowIDs: [cgWindow],
            windowIDsByPID: [pid: [cgWindow]],
            alphaByWindowID: [:],
            boundsByWindowID: bounds
        )
    }

    private func makeApp(
        bounds: CGRect? = nil,
        displayUUID: String?,
        isMinimized: Bool = false,
        isHidden: Bool = false,
        token: String? = nil
    ) -> AppEntry {
        let seat = WindowEntry(
            cgWindowID: cgWindow,
            token: token ?? "tabgrp-\(pid)-s1",
            title: "Window",
            bounds: bounds ?? frameOnA,
            isMinimized: isMinimized,
            isFocused: false,
            everSeenVisible: true,
            displayUUID: displayUUID
        )
        return AppEntry(
            pid: pid,
            bundleIdentifier: "com.example.fixture",
            appName: "Fixture",
            activationPolicy: .regular,
            executablePath: "/Applications/Fixture.app",
            windowsByID: [cgWindow: seat],
            windowOrder: [cgWindow],
            isHidden: isHidden
        )
    }

    private func makeSnapshot(bounds: CGRect, isMinimized: Bool, cgWindowID: CGWindowID? = nil) -> AXWindowSnapshot {
        AXWindowSnapshot(
            pid: pid,
            cgWindowID: cgWindowID ?? cgWindow,
            titleRead: .value("Window"),
            bounds: bounds,
            role: kAXWindowRole as String,
            subrole: kAXStandardWindowSubrole as String,
            isMinimized: isMinimized,
            isFocusedWindow: false,
            element: AXUIElementCreateApplication(pid)
        )
    }
}

private struct DisplayAttributionNoopReader: AppTrackerWindowReading {
    func windows(forPID pid: pid_t) -> [AXWindowSnapshot] { [] }
    func windowReadResult(forPID pid: pid_t) -> AXWindowReadResult { .success([]) }
    func inventoryWindows(forPID pid: pid_t, messagingTimeout: TimeInterval) -> AXWindowReadResult { .success([]) }
}

private struct DisplayAttributionFixedProcessProvider: AppTrackerProcessProviding {
    func isAlive(pid: pid_t) -> Bool { true }

    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity {
        ScanAdmissionDecision.ProcessIdentity(pid: pid, startTimeSec: 1, startTimeUsec: 2, bundleID: bundleID)
    }
}
