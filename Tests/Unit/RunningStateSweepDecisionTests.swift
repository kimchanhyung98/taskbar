import AppKit
import XCTest

@testable import Taskbar

final class RunningStateSweepDecisionTests: XCTestCase {
    private typealias Decision = RunningStateSweepDecision

    private func generation(_ pid: pid_t, second: Int64 = 1) -> Decision.Generation {
        Decision.Generation(pid: pid, startTimeSeconds: second, startTimeMicroseconds: 0)
    }

    func testDeadTrackedProcessIsRemovedWhenWorkspaceObservationIsMissing() {
        let old = generation(10)
        let plan = Decision.plan(
            trackedByPID: [10: .init(generation: old, bundleID: "com.dead", isHidden: false)],
            observationsByPID: [:],
            currentGenerationsByPID: [10: nil]
        )
        XCTAssertEqual(plan.removals, [.init(pid: 10, generation: old, reason: .processGone)])
    }

    func testMissingWorkspaceObservationForLiveProcessIsUnknownAndPreserved() {
        let live = generation(11)
        let plan = Decision.plan(
            trackedByPID: [11: .init(generation: live, bundleID: "com.live", isHidden: false)],
            observationsByPID: [:],
            currentGenerationsByPID: [11: live]
        )
        XCTAssertTrue(plan.removals.isEmpty)
        XCTAssertTrue(plan.nonRegularConfirmations.isEmpty)
    }

    func testPIDReuseRemovesOldGenerationAndAddsCurrentRegularGeneration() {
        let old = generation(12)
        let replacement = generation(12, second: 2)
        let observation = Decision.Observation(
            generation: replacement,
            bundleID: "com.new",
            isHidden: false,
            activationPolicy: .regular
        )
        let plan = Decision.plan(
            trackedByPID: [12: .init(generation: old, bundleID: "com.old", isHidden: false)],
            observationsByPID: [12: observation],
            currentGenerationsByPID: [12: replacement]
        )
        XCTAssertEqual(plan.removals, [.init(pid: 12, generation: old, reason: .generationChanged)])
        XCTAssertEqual(plan.regularUpserts, [observation])
    }

    func testRegularObservationAddsOrUpdatesHiddenState() {
        let live = generation(13)
        let observation = Decision.Observation(
            generation: live,
            bundleID: "com.app",
            isHidden: true,
            activationPolicy: .regular
        )
        let plan = Decision.plan(
            trackedByPID: [:],
            observationsByPID: [13: observation],
            currentGenerationsByPID: [13: live]
        )
        XCTAssertEqual(plan.regularUpserts, [observation])
    }

    func testExplicitNonRegularObservationRequestsConfirmationOnlyForTrackedGeneration() {
        let live = generation(14)
        let observation = Decision.Observation(
            generation: live,
            bundleID: "com.app",
            isHidden: false,
            activationPolicy: .nonRegular
        )
        let plan = Decision.plan(
            trackedByPID: [14: .init(generation: live, bundleID: "com.app", isHidden: false)],
            observationsByPID: [14: observation],
            currentGenerationsByPID: [14: live]
        )
        XCTAssertEqual(plan.nonRegularConfirmations, [observation])
        XCTAssertTrue(plan.removals.isEmpty)
    }
}

@MainActor
final class RunningApplicationStoreSweepTests: XCTestCase {
    private final class TestApplication: NSRunningApplication, @unchecked Sendable {
        override var bundleIdentifier: String? { "test.taskbar.frontmost" }
    }

    private final class TestWorkspace: NSWorkspace {
        private let notifications = NotificationCenter()
        private let frontmost = TestApplication()
        override var notificationCenter: NotificationCenter { notifications }
        override var frontmostApplication: NSRunningApplication? { frontmost }
    }

    private final class Box {
        var observations: [RunningStateSweepDecision.Observation] = []
        var generations: [pid_t: RunningStateSweepDecision.Generation] = [:]
    }

    func testActivationCallbackSeedsCurrentAppAndStopsWithTheStore() async {
        let workspace = TestWorkspace()
        let payload = [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]
        var activations: [String?] = []
        var callback: XCTestExpectation?
        let store = RunningApplicationStore(
            workspace: workspace,
            generationProvider: { _ in nil },
            workspaceObservationProvider: { [] },
            onActivation: {
                activations.append($0)
                callback?.fulfill()
            }
        )
        store.start()
        defer { store.stop() }
        XCTAssertEqual(activations, ["test.taskbar.frontmost"])
        activations.removeAll()

        let launch = expectation(description: "실행 알림은 활성화 콜백을 호출하지 않음")
        launch.isInverted = true
        callback = launch
        workspace.notificationCenter.post(
            name: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            userInfo: payload
        )
        await fulfillment(of: [launch], timeout: 0.1)
        XCTAssertTrue(activations.isEmpty)

        let activated = expectation(description: "활성화한 앱 전달")
        callback = activated
        workspace.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: payload
        )
        await fulfillment(of: [activated], timeout: 2)
        XCTAssertEqual(activations, [NSRunningApplication.current.bundleIdentifier])

        store.stop()
        let stopped = expectation(description: "중지 후 활성화 콜백 없음")
        stopped.isInverted = true
        callback = stopped
        workspace.notificationCenter.post(
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            userInfo: payload
        )
        await fulfillment(of: [stopped], timeout: 0.1)
        XCTAssertEqual(activations.count, 1)
    }

    func testInjectedSweepClearsAStaleRunningProjectionWithoutTerminationNotification() {
        let box = Box()
        let generation = RunningStateSweepDecision.Generation(
            pid: 91,
            startTimeSeconds: 100,
            startTimeMicroseconds: 0
        )
        box.generations[91] = generation
        box.observations = [
            .init(
                generation: generation,
                bundleID: "com.example.stale",
                isHidden: false,
                activationPolicy: .regular
            )
        ]
        let store = RunningApplicationStore(
            generationProvider: { box.generations[$0] },
            workspaceObservationProvider: { box.observations }
        )

        store.start()
        XCTAssertEqual(store.runningBundleIDs, ["com.example.stale"])

        box.observations = []
        box.generations[91] = nil
        store.reconcileWithWorkspace()
        XCTAssertTrue(store.runningBundleIDs.isEmpty)
        store.stop()
    }

    func testConfirmedNonRegularRemovalCanRecoverFromLaterRegularSweep() {
        let box = Box()
        let generation = RunningStateSweepDecision.Generation(
            pid: 92,
            startTimeSeconds: 200,
            startTimeMicroseconds: 0
        )
        box.generations[92] = generation
        box.observations = [
            .init(
                generation: generation,
                bundleID: "com.example.policy",
                isHidden: false,
                activationPolicy: .regular
            )
        ]
        let store = RunningApplicationStore(
            generationProvider: { box.generations[$0] },
            workspaceObservationProvider: { box.observations }
        )
        store.start()

        store.confirmNonRegular(pid: 92, generation: generation, bundleID: "com.example.policy")
        XCTAssertTrue(store.runningBundleIDs.isEmpty)

        store.reconcileWithWorkspace()
        XCTAssertEqual(store.runningBundleIDs, ["com.example.policy"])
        store.stop()
    }
}
