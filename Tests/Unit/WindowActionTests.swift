import AppKit
import XCTest

final class WindowActionTests: XCTestCase {
    func testToggleRequiresActiveStateAndCurrentFrontmostWindow() {
        let id = WindowID(rawValue: "cg-1")
        let active = LifecycleActionPlanner.plan(intent: .toggle(id), snapshot: snapshot(windowID: id, status: .active))
        XCTAssertEqual(active.resolved(isFrontmost: true).kind, .minimizeWindow)
        XCTAssertEqual(active.resolved(isFrontmost: false).kind, .activateWindow)

        for status in [WindowStatus.inactive, .minimized, .hidden] {
            let plan = LifecycleActionPlanner.plan(
                intent: .toggle(id),
                snapshot: snapshot(windowID: id, status: status)
            )
            guard case .ready(let request) = plan else { return XCTFail("복원에는 전면 확인이 필요하지 않음") }
            XCTAssertEqual(request.kind, .activateWindow)
        }
    }

    func testToggleAlternatesViaOptimisticStateWhileSnapshotIsStale() {
        let id = WindowID(rawValue: "cg-optimistic")
        let stale = snapshot(windowID: id, status: .active)
        for status in [WindowStatus.minimized, .active] {
            let plan = LifecycleActionPlanner.plan(
                intent: .toggle(id),
                snapshot: stale,
                optimisticStates: [id.rawValue: OptimisticWindowState(status: status, createdAt: Date())]
            )
            XCTAssertEqual(
                plan.resolved(isFrontmost: true).kind,
                status == .minimized ? .activateWindow : .minimizeWindow
            )
            XCTAssertEqual(plan.resolved(isFrontmost: false).kind, .activateWindow)
        }
    }

    @MainActor
    func testToggleWithStaleOptimisticActiveButAppNotFrontmostPlansActivate() {
        let id = WindowID(rawValue: "cg-stale-optimistic")
        let pipeline = IntentPipeline(
            isAppFrontmost: { _ in false },
            readWindowFrontmost: { _ in
                XCTFail("백그라운드 앱에는 AX 조회가 필요하지 않음")
                return true
            }
        )
        let lingering = [id.rawValue: OptimisticWindowState(status: .active, createdAt: Date())]
        for status in [WindowStatus.active, .inactive] {
            var current = snapshot(windowID: id, status: status)
            current.windows[id]?.cgWindowID = 1
            var request: PlatformActionRequest?
            pipeline.plan(.toggle(id), state: { (current, lingering) }, perform: { request = $0 })
            XCTAssertEqual(request?.kind, .activateWindow)
        }
    }

    func testToggleDoesNotMinimizeAppLevelFallbacks() {
        let id = WindowID(rawValue: "app-com.electron.lark")
        for status in [WindowStatus.active, .inactive, .minimized, .hidden] {
            let plan = LifecycleActionPlanner.plan(
                intent: .toggle(id),
                snapshot: snapshot(windowID: id, status: status)
            )
            guard case .ready(let request) = plan else { return XCTFail("앱 항목에는 창 전면 판정이 필요하지 않음") }
            XCTAssertEqual(request.kind, .activateWindow)
        }
    }

    @MainActor
    func testToggleRechecksWindowStatusAfterReadingFrontmostOffMainThread() async {
        let id = WindowID(rawValue: "cg-verified")
        var current = snapshot(windowID: id, status: .active)
        current.windows[id]?.cgWindowID = 1
        let started = expectation(description: "전면 조회 시작")
        let completed = expectation(description: "최신 상태로 실행")
        let resume = XCTestExpectation(description: "전면 조회 결과 반환")
        let pipeline = IntentPipeline(
            isAppFrontmost: { _ in true },
            readWindowFrontmost: { _ in
                XCTAssertFalse(Thread.isMainThread)
                started.fulfill()
                XCTAssertEqual(XCTWaiter.wait(for: [resume], timeout: 3), .completed)
                return true
            }
        )
        pipeline.plan(
            .toggle(id),
            state: { (current, [:]) },
            perform: { request in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertEqual(request.kind, .activateWindow)
                completed.fulfill()
            }
        )
        await fulfillment(of: [started], timeout: 3)
        current.windows[id]?.status = .minimized
        resume.fulfill()
        await fulfillment(of: [completed], timeout: 3)
    }

    @MainActor
    func testForegroundCheckDropsReplacedAndClosingWindows() async {
        let id = WindowID(rawValue: "cg-replaced")
        var original = snapshot(windowID: id, status: .active)
        original.windows[id]?.cgWindowID = 1
        let pipeline = IntentPipeline(isAppFrontmost: { _ in true }, readWindowFrontmost: { _ in true })
        for status in [WindowStatus.active, .closedPending, .disappeared] {
            var latest = original
            if status == .active {
                latest.windows[id]?.cgWindowID = 2
            } else {
                latest.windows[id]?.status = status
            }
            let rechecked = expectation(description: "조회 후 현재 창 재검사")
            var requested = false
            var performed = false
            pipeline.plan(
                .toggle(id),
                state: {
                    if requested {
                        rechecked.fulfill()
                        return (latest, [:])
                    }
                    requested = true
                    return (original, [:])
                },
                perform: { _ in performed = true }
            )
            await fulfillment(of: [rechecked], timeout: 3)
            XCTAssertFalse(performed)
        }
    }

    @MainActor
    func testRepeatToggleWhileCheckingForegroundKeepsWindowVisible() async {
        let id = WindowID(rawValue: "cg-repeat")
        var current = snapshot(windowID: id, status: .active)
        current.windows[id]?.cgWindowID = 1
        let started = expectation(description: "첫 클릭의 전면 조회")
        let obsolete = expectation(description: "첫 클릭의 늦은 최소화")
        obsolete.isInverted = true
        let resume = XCTestExpectation(description: "전면 조회 결과 반환")
        let pipeline = IntentPipeline(
            isAppFrontmost: { _ in true },
            readWindowFrontmost: { _ in
                started.fulfill()
                XCTAssertEqual(XCTWaiter.wait(for: [resume], timeout: 3), .completed)
                return true
            }
        )
        pipeline.plan(.toggle(id), state: { (current, [:]) }, perform: { _ in obsolete.fulfill() })
        await fulfillment(of: [started], timeout: 3)
        var latest: PlatformActionRequest?
        pipeline.plan(.toggle(id), state: { (current, [:]) }, perform: { latest = $0 })
        XCTAssertEqual(latest?.kind, .activateWindow)
        resume.fulfill()
        await fulfillment(of: [obsolete], timeout: 0.1)
    }

    func testFrontmostWindowRequiresMatchingFocusAndVisibleIdentity() {
        var target = snapshot(windowID: WindowID(rawValue: "cg-1"), status: .active).windows.values.first!
        target.cgWindowID = 1
        let visible = cgWindow(id: 1, pid: 1, frame: CGRect(x: 20, y: 20, width: 400, height: 300))
        for focusedID: CGWindowID? in [nil, 2] {
            XCTAssertFalse(
                LifecycleActionPlanner.isFocusedAndUncovered(
                    target,
                    focusedWindowID: focusedID,
                    windows: [visible],
                    excludingPID: 999
                )
            )
        }
        XCTAssertFalse(
            LifecycleActionPlanner.isFocusedAndUncovered(
                target,
                focusedWindowID: 1,
                windows: [],
                excludingPID: 999
            )
        )
        var wrongOwner = visible
        wrongOwner[kCGWindowOwnerPID as String] = 2
        XCTAssertFalse(
            LifecycleActionPlanner.isFocusedAndUncovered(
                target,
                focusedWindowID: 1,
                windows: [wrongOwner],
                excludingPID: 999
            )
        )
        target.cgWindowID = nil
        XCTAssertFalse(
            LifecycleActionPlanner.isFocusedAndUncovered(
                target,
                focusedWindowID: 1,
                windows: [visible],
                excludingPID: 999
            )
        )
    }

    func testOverlappingFrontWindowPreventsMinimizeForSameAndOtherApps() {
        var target = snapshot(windowID: WindowID(rawValue: "cg-1"), status: .active).windows.values.first!
        target.cgWindowID = 1
        let visible = cgWindow(id: 1, pid: 1, frame: CGRect(x: 20, y: 20, width: 400, height: 300))
        for pid: Int32 in [1, 2] {
            for layer in [0, 3] {
                let covering = cgWindow(
                    id: 2,
                    pid: pid,
                    frame: CGRect(x: 410, y: 310, width: 100, height: 100),
                    layer: layer
                )
                XCTAssertFalse(
                    LifecycleActionPlanner.isFocusedAndUncovered(
                        target,
                        focusedWindowID: 1,
                        windows: [covering, visible],
                        excludingPID: 999
                    )
                )
                XCTAssertTrue(
                    LifecycleActionPlanner.isFocusedAndUncovered(
                        target,
                        focusedWindowID: 1,
                        windows: [visible, covering],
                        excludingPID: 999
                    )
                )
            }
        }
    }

    func testUncoveredWindowIgnoresOtherScreenAndTransparentDesktopOrTaskbarWindows() {
        var target = snapshot(windowID: WindowID(rawValue: "cg-1"), status: .active).windows.values.first!
        target.cgWindowID = 1
        target.bounds = CGRect(x: -500, y: 20, width: 400, height: 300)
        let currentFrame = CGRect(x: 20, y: 20, width: 400, height: 300)
        let windows = [
            cgWindow(id: 2, pid: 2, frame: CGRect(x: -500, y: 20, width: 400, height: 300)),
            cgWindow(id: 3, pid: 3, frame: currentFrame, alpha: 0),
            cgWindow(id: 4, pid: 4, frame: currentFrame, layer: -1),
            cgWindow(id: 5, pid: 999, frame: currentFrame, layer: 3),
            cgWindow(id: 1, pid: 1, frame: currentFrame),
        ]
        XCTAssertTrue(
            LifecycleActionPlanner.isFocusedAndUncovered(
                target,
                focusedWindowID: 1,
                windows: windows,
                excludingPID: 999
            )
        )
    }

    func testMissingWindowGeometryDoesNotAuthorizeMinimize() {
        var target = snapshot(windowID: WindowID(rawValue: "cg-1"), status: .active).windows.values.first!
        target.cgWindowID = 1
        let visible = cgWindow(id: 1, pid: 1, frame: CGRect(x: 20, y: 20, width: 400, height: 300))
        var unreadTarget = visible
        unreadTarget.removeValue(forKey: kCGWindowBounds as String)
        var unreadCover = cgWindow(id: 2, pid: 2, frame: CGRect(x: 30, y: 30, width: 200, height: 200))
        unreadCover.removeValue(forKey: kCGWindowBounds as String)
        for windows in [[unreadTarget], [unreadCover, visible]] {
            XCTAssertFalse(
                LifecycleActionPlanner.isFocusedAndUncovered(
                    target,
                    focusedWindowID: 1,
                    windows: windows,
                    excludingPID: 999
                )
            )
        }
    }

    private func cgWindow(id: UInt32, pid: Int32, frame: CGRect, layer: Int = 0, alpha: Double = 1) -> [String: Any] {
        [
            kCGWindowNumber as String: id,
            kCGWindowOwnerPID as String: pid,
            kCGWindowBounds as String: frame.dictionaryRepresentation,
            kCGWindowLayer as String: layer,
            kCGWindowAlpha as String: alpha,
        ]
    }

    // 숨긴 창을 클릭하면 창 활성화를 계획.
    func testToggleOnHiddenWindowPlansActivate() {
        let id = WindowID(rawValue: "cg-hidden")
        let hiddenSnapshot = snapshot(windowID: id, status: .hidden)

        XCTAssertEqual(
            LifecycleActionPlanner.plan(intent: .toggle(id), snapshot: hiddenSnapshot).resolved(isFrontmost: true).kind,
            .activateWindow
        )
    }

    func testMinimizeFeedbackAcceptsTemporaryDisappearance() {
        let id = WindowID(rawValue: "cg-2")
        var feedback = IntentFeedbackState()
        feedback.begin(windowID: id.rawValue, action: .minimize, at: Date())

        feedback.reconcile(snapshot: snapshot(windowID: id, status: .disappeared), now: Date())

        XCTAssertEqual(feedback.entriesByWindowID[id.rawValue]?.phase, .success)
    }

    func testActivateFeedbackSucceedsImmediatelyWhenExecutionSucceeds() {
        let id = WindowID(rawValue: "cg-activate")
        var feedback = IntentFeedbackState()
        let requestID = feedback.begin(windowID: id.rawValue, action: .activate, at: Date())

        feedback.finish(requestID, success: true, at: Date())

        XCTAssertEqual(feedback.entriesByWindowID[id.rawValue]?.phase, .success)
    }

    @MainActor
    func testPendingLaunchRejectsOnlyActivationAndToggleForTheSameAppFallback() {
        let pipeline = IntentPipeline()
        let id = WindowID(rawValue: "app-editor")
        XCTAssertFalse(pipeline.accept(.activate(id), launchingBundleIDs: ["editor"]))
        XCTAssertFalse(pipeline.accept(.toggle(id), launchingBundleIDs: ["editor"]))
        XCTAssertTrue(pipeline.accept(.activate(WindowID(rawValue: "cg-1")), launchingBundleIDs: ["editor"]))
        XCTAssertTrue(pipeline.accept(.activate(id), launchingBundleIDs: ["editor.beta"]))
        XCTAssertTrue(pipeline.accept(.quit(id), launchingBundleIDs: ["editor"]))
        XCTAssertTrue(pipeline.accept(.toggle(id), launchingBundleIDs: []))
    }

    @MainActor
    func testRuntimeFeedbackResetInvalidatesExecutionAcrossRestart() {
        let pipeline = IntentPipeline()
        let id = WindowID(rawValue: "cg-restart")
        let activate = PlatformActionRequest(kind: .activateWindow, windowID: id)
        let old = pipeline.registerPending(intent: .activate(id), request: activate)
        pipeline.resetFeedback()
        XCTAssertFalse(pipeline.feedbackState.isExecuting(old))

        let current = pipeline.registerPending(intent: .activate(id), request: activate)
        pipeline.registerExecutionResult(old, success: false)
        XCTAssertTrue(pipeline.feedbackState.isExecuting(current))
        XCTAssertEqual(pipeline.feedbackState.entriesByWindowID[id.rawValue]?.phase, .pending)
    }

    func testActivateFeedbackDoesNotFlipBackToFailureAfterInactiveObservation() {
        let id = WindowID(rawValue: "cg-activate")
        var feedback = IntentFeedbackState()
        let now = Date()
        let requestID = feedback.begin(windowID: id.rawValue, action: .activate, at: now)
        feedback.finish(requestID, success: true, at: now)

        feedback.reconcile(
            snapshot: snapshot(windowID: id, status: .inactive),
            now: now.addingTimeInterval(0.5)
        )

        XCTAssertEqual(feedback.entriesByWindowID[id.rawValue]?.phase, .success)
    }

    /// 같은 프로세스의 다른 창이 활성화됐을 때 남은 활성 예측을 해제해 다음 클릭이 최소화로 잘못 처리되는 현상을 방지.
    func testOptimisticActiveSupersededByActiveSibling() {
        let w1 = WindowID(rawValue: "cg-sibling-1")
        let w2 = WindowID(rawValue: "cg-sibling-2")

        func record(_ id: WindowID, pid: Int32, status: WindowStatus) -> WindowRecord {
            WindowRecord(
                id: id,
                appID: AppID(rawValue: "test-app"),
                pid: pid,
                bundleIdentifier: nil,
                title: "Test",
                bounds: nil,
                status: status
            )
        }
        func makeSnapshot(_ records: [WindowRecord]) -> DockSnapshot {
            DockSnapshot(
                windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
                orderedWindowIDs: records.map(\.id)
            )
        }

        let now = Date()
        func superseded(
            predicted: WindowStatus,
            snapshot: DockSnapshot,
            optimisticStates: [String: OptimisticWindowState] = [:]
        ) -> Bool {
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: OptimisticWindowState(status: predicted, createdAt: now),
                now: now,
                optimisticStates: optimisticStates,
                snapshot: snapshot,
                handoffGraceEnabled: true
            )
        }

        // 같은 프로세스의 다른 창이 활성 상태면 예측 해제.
        XCTAssertTrue(
            superseded(
                predicted: .active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .active)])
            )
        )
        // 다른 프로세스의 활성 창은 현재 예측에 영향을 주지 않음.
        XCTAssertFalse(
            superseded(
                predicted: .active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 2, status: .active)])
            )
        )
        // 같은 앱에서 다른 활성 창이 확인되지 않으면 예측 유지.
        XCTAssertFalse(
            superseded(
                predicted: .active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .inactive)])
            )
        )
        // 최소화 예측은 다른 창의 활성 상태와 무관.
        XCTAssertFalse(
            superseded(
                predicted: .minimized,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .active)])
            )
        )
        // 대상 창 자체의 활성화는 별도 확인 경로에서 처리.
        XCTAssertFalse(
            superseded(
                predicted: .active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .active)])
            )
        )
        // 다른 창에 최소화 요청이 진행 중이면 이전 활성 스냅샷만으로 예측을 해제하지 않음.
        XCTAssertFalse(
            superseded(
                predicted: .active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .active)]),
                optimisticStates: [w2.rawValue: OptimisticWindowState(status: .minimized, createdAt: now)]
            )
        )
        // 다른 창에 활성화 요청이 있으면 그 창의 활성 스냅샷을 신뢰.
        XCTAssertTrue(
            superseded(
                predicted: .active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .active)]),
                optimisticStates: [w2.rawValue: OptimisticWindowState(status: .active, createdAt: now)]
            )
        )
    }

    /// 복원 애니메이션 중에는 같은 앱의 기존 창에 포커스가 잠시 남을 수 있음.
    /// 1.5초 유예 중에는 다른 창의 활성화 요청이 있어야 복원 예측을 해제.
    func testRestoreOriginOptimisticActiveSurvivesTransientSiblingActive() {
        let w1 = WindowID(rawValue: "cg-restore-1")
        let w2 = WindowID(rawValue: "cg-restore-2")
        func record(_ id: WindowID, pid: Int32, status: WindowStatus) -> WindowRecord {
            WindowRecord(
                id: id,
                appID: AppID(rawValue: "test-app"),
                pid: pid,
                bundleIdentifier: nil,
                title: "Test",
                bounds: nil,
                status: status
            )
        }
        func makeSnapshot(_ records: [WindowRecord]) -> DockSnapshot {
            DockSnapshot(
                windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
                orderedWindowIDs: records.map(\.id)
            )
        }
        let now = Date()
        // 복원 중인 창이 아직 스냅샷에 반영되지 않은 상태.
        let handoffSnapshot = makeSnapshot([
            record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .active),
        ])
        let restoreOrigin = OptimisticWindowState(status: .active, createdAt: now, focusHandoffGrace: true)

        // 유예 중에는 복원 예측 유지.
        XCTAssertFalse(
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: restoreOrigin,
                now: now,
                optimisticStates: [w1.rawValue: restoreOrigin],
                snapshot: handoffSnapshot,
                handoffGraceEnabled: true
            )
        )
        // 일반 활성화 예측에는 복원 유예를 적용하지 않음.
        XCTAssertTrue(
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: OptimisticWindowState(status: .active, createdAt: now),
                now: now,
                optimisticStates: [:],
                snapshot: handoffSnapshot,
                handoffGraceEnabled: true
            )
        )
        // 유예 시간이 지나면 다른 창의 활성 상태를 반영.
        XCTAssertTrue(
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: restoreOrigin,
                now: now.addingTimeInterval(OptimisticWindowState.handoffSupersessionGrace + 0.1),
                optimisticStates: [w1.rawValue: restoreOrigin],
                snapshot: handoffSnapshot,
                handoffGraceEnabled: true
            )
        )
        // 다른 창을 직접 활성화하면 그 요청을 우선.
        XCTAssertTrue(
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: restoreOrigin,
                now: now,
                optimisticStates: [
                    w1.rawValue: restoreOrigin,
                    w2.rawValue: OptimisticWindowState(status: .active, createdAt: now),
                ],
                snapshot: handoffSnapshot,
                handoffGraceEnabled: true
            )
        )
        // 유예 설정을 끄면 기본 판정을 사용.
        XCTAssertTrue(
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: restoreOrigin,
                now: now,
                optimisticStates: [w1.rawValue: restoreOrigin],
                snapshot: handoffSnapshot,
                handoffGraceEnabled: false
            )
        )
        // 다른 활성 창이 없으면 유예 여부와 관계없이 예측 유지.
        XCTAssertFalse(
            OptimisticWindowState.supersededByActiveSibling(
                windowID: w1.rawValue,
                state: restoreOrigin,
                now: now,
                optimisticStates: [w1.rawValue: restoreOrigin],
                snapshot: makeSnapshot([
                    record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .inactive),
                ]),
                handoffGraceEnabled: true
            )
        )
    }

    /// 시스템의 포커스 인계 예측은 실제 창이 숨김 또는 최소화 상태면 해제. 사용자가 직접 요청한 복원은 유지.
    func testSystemPredictionFalsifiedOnlyClearsSystemPredictions() {
        let now = Date()
        let prediction = OptimisticWindowState(
            status: .active,
            createdAt: now,
            focusHandoffGrace: true,
            systemPredicted: true
        )
        let userRestore = OptimisticWindowState(status: .active, createdAt: now, focusHandoffGrace: true)

        // 숨김 또는 최소화 스냅샷은 시스템의 활성 예측과 모순.
        XCTAssertTrue(OptimisticWindowState.systemPredictionFalsified(state: prediction, actual: .minimized))
        XCTAssertTrue(OptimisticWindowState.systemPredictionFalsified(state: prediction, actual: .hidden))
        // 비활성 스냅샷은 인계 완료를 기다리는 중일 수 있음.
        XCTAssertFalse(OptimisticWindowState.systemPredictionFalsified(state: prediction, actual: .inactive))
        // 사용자가 요청한 복원은 대기 중인 동작으로 유지.
        XCTAssertFalse(OptimisticWindowState.systemPredictionFalsified(state: userRestore, actual: .minimized))
        // 활성화 이외의 예측에는 적용하지 않음.
        XCTAssertFalse(
            OptimisticWindowState.systemPredictionFalsified(
                state: OptimisticWindowState(status: .minimized, createdAt: now, systemPredicted: true),
                actual: .inactive
            )
        )
    }

    /// 같은 앱의 다른 창으로 포커스가 이동 중이면 이전 활성 상태만으로 최소화하지 않도록 다시 활성화.
    func testSiblingActivationInFlightDowngradesMinimizeToActivate() {
        let w1 = WindowID(rawValue: "cg-inflight-1")
        let w2 = WindowID(rawValue: "cg-inflight-2")
        func record(_ id: WindowID, pid: Int32, status: WindowStatus) -> WindowRecord {
            WindowRecord(
                id: id,
                appID: AppID(rawValue: "test-app"),
                pid: pid,
                bundleIdentifier: nil,
                title: "Test",
                bounds: nil,
                status: status
            )
        }
        func makeSnapshot(_ records: [WindowRecord]) -> DockSnapshot {
            DockSnapshot(
                windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
                orderedWindowIDs: records.map(\.id)
            )
        }
        let optimisticW2Active = ["cg-inflight-2": OptimisticWindowState(status: .active, createdAt: Date())]

        // 같은 앱의 다른 창에서 활성화가 확인되기 전까지는 전환 중.
        XCTAssertTrue(
            OptimisticWindowState.siblingActivationInFlight(
                windowID: w1.rawValue,
                optimisticStates: optimisticW2Active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .active), record(w2, pid: 1, status: .inactive)])
            )
        )
        // 스냅샷에서 활성화가 확인되면 전환 완료.
        XCTAssertFalse(
            OptimisticWindowState.siblingActivationInFlight(
                windowID: w1.rawValue,
                optimisticStates: optimisticW2Active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .active)])
            )
        )
        // 다른 프로세스의 활성화는 독립적으로 취급.
        XCTAssertFalse(
            OptimisticWindowState.siblingActivationInFlight(
                windowID: w1.rawValue,
                optimisticStates: optimisticW2Active,
                snapshot: makeSnapshot([record(w1, pid: 1, status: .active), record(w2, pid: 2, status: .inactive)])
            )
        )
        // 현재 창의 예측은 다른 창의 전환에서 제외.
        XCTAssertFalse(
            OptimisticWindowState.siblingActivationInFlight(
                windowID: w1.rawValue,
                optimisticStates: ["cg-inflight-1": OptimisticWindowState(status: .active, createdAt: Date())],
                snapshot: makeSnapshot([record(w1, pid: 1, status: .active)])
            )
        )
        // 같은 앱의 두 번째 창으로 포커스가 이동 중이라면 첫 창 클릭은 활성화로 처리.
        XCTAssertEqual(
            LifecycleActionPlanner.plan(
                intent: .toggle(w1),
                snapshot: makeSnapshot([record(w1, pid: 1, status: .active), record(w2, pid: 1, status: .inactive)]),
                optimisticStates: optimisticW2Active
            ).resolved(isFrontmost: true).kind,
            .activateWindow
        )
        // 전환 중인 다른 창이 없으면 기본 클릭 동작을 유지.
        XCTAssertEqual(
            LifecycleActionPlanner.plan(
                intent: .toggle(w1),
                snapshot: makeSnapshot([record(w1, pid: 1, status: .active), record(w2, pid: 1, status: .inactive)])
            ).resolved(isFrontmost: true).kind,
            .minimizeWindow
        )
        // 두 번째 창의 요청이 첫 창의 활성 예측보다 최신이면 포커스 이동 중으로 판정.
        let base = Date()
        var both = ["cg-inflight-2": OptimisticWindowState(status: .active, createdAt: base)]
        both["cg-inflight-1"] = OptimisticWindowState(status: .active, createdAt: base.addingTimeInterval(-1.0))
        XCTAssertEqual(
            LifecycleActionPlanner.plan(
                intent: .toggle(w1),
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .inactive)]),
                optimisticStates: both
            ).resolved(isFrontmost: true).kind,
            .activateWindow
        )
        // 첫 창의 재활성화가 가장 최근이면 같은 창의 연속 클릭으로 보고 최소화.
        var ownNewer = ["cg-inflight-2": OptimisticWindowState(status: .active, createdAt: base)]
        ownNewer["cg-inflight-1"] = OptimisticWindowState(status: .active, createdAt: base.addingTimeInterval(1.0))
        XCTAssertEqual(
            LifecycleActionPlanner.plan(
                intent: .toggle(w1),
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .inactive)]),
                optimisticStates: ownNewer
            ).resolved(isFrontmost: true).kind,
            .minimizeWindow
        )
        // 동일한 시각이면 활성화를 우선.
        var tied = ["cg-inflight-2": OptimisticWindowState(status: .active, createdAt: base)]
        tied["cg-inflight-1"] = OptimisticWindowState(status: .active, createdAt: base)
        XCTAssertEqual(
            LifecycleActionPlanner.plan(
                intent: .toggle(w1),
                snapshot: makeSnapshot([record(w1, pid: 1, status: .inactive), record(w2, pid: 1, status: .inactive)]),
                optimisticStates: tied
            ).resolved(isFrontmost: true).kind,
            .activateWindow
        )
    }

    /// 앱을 미리 활성화해도 다른 창이 앞으로 나오지 않도록 같은 앱의 나머지 창이 모두 최소화된 경우에만 허용.
    func testMinimizedRestorePreActivation() {
        let t1 = WindowID(rawValue: "cg-restore-1")
        let t2 = WindowID(rawValue: "cg-restore-2")
        func record(_ id: WindowID, pid: Int32, status: WindowStatus) -> WindowRecord {
            WindowRecord(
                id: id,
                appID: AppID(rawValue: "test-app"),
                pid: pid,
                bundleIdentifier: nil,
                title: "Test",
                bounds: nil,
                status: status
            )
        }
        func makeSnapshot(_ records: [WindowRecord]) -> DockSnapshot {
            DockSnapshot(
                windows: Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) }),
                orderedWindowIDs: records.map(\.id)
            )
        }
        let target = record(t1, pid: 1, status: .minimized)

        // 다른 창이 없으면 미리 활성화 가능.
        XCTAssertTrue(
            MinimizedRestorePreActivation.canPreActivate(
                snapshot: makeSnapshot([target]),
                target: target
            )
        )
        // 다른 창이 모두 최소화된 경우 미리 활성화 가능.
        XCTAssertTrue(
            MinimizedRestorePreActivation.canPreActivate(
                snapshot: makeSnapshot([target, record(t2, pid: 1, status: .minimized)]),
                target: target
            )
        )
        // 같은 앱의 다른 창이 보이면 미리 활성화하지 않음.
        XCTAssertFalse(
            MinimizedRestorePreActivation.canPreActivate(
                snapshot: makeSnapshot([target, record(t2, pid: 1, status: .inactive)]),
                target: target
            )
        )
        XCTAssertFalse(
            MinimizedRestorePreActivation.canPreActivate(
                snapshot: makeSnapshot([target, record(t2, pid: 1, status: .active)]),
                target: target
            )
        )
        // 앱 활성화는 숨긴 창까지 다시 표시할 수 있음.
        XCTAssertFalse(
            MinimizedRestorePreActivation.canPreActivate(
                snapshot: makeSnapshot([target, record(t2, pid: 1, status: .hidden)]),
                target: target
            )
        )
        // 다른 앱의 보이는 창은 대상에서 제외.
        XCTAssertTrue(
            MinimizedRestorePreActivation.canPreActivate(
                snapshot: makeSnapshot([target, record(t2, pid: 2, status: .active)]),
                target: target
            )
        )
    }

    private func snapshot(windowID: WindowID, status: WindowStatus) -> DockSnapshot {
        DockSnapshot(
            windows: [
                windowID: WindowRecord(
                    id: windowID,
                    appID: AppID(rawValue: "test-app"),
                    pid: 1,
                    bundleIdentifier: nil,
                    title: "Test",
                    bounds: nil,
                    status: status
                )
            ],
            orderedWindowIDs: [windowID]
        )
    }
}
