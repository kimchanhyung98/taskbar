import Foundation

struct ProcessedObservation {
    let observation: SystemObservation
    let identity: IdentityDecision
    let lifecycle: LifecycleDecision
}

/// 한 관측을 같은 스냅샷에 대해 식별·상태 전이·배치한 뒤 결과를 한 번 반영.
@MainActor
final class ObservationPipeline {
    private let state: DockState
    private let identity: WindowIdentityEngine
    private let transitions: LifecycleTransitionEngine
    private let placement: PlacementEngine
    private let pendingCloseTracker: PendingCloseTracker

    init(
        state: DockState,
        identity: WindowIdentityEngine,
        transitions: LifecycleTransitionEngine,
        placement: PlacementEngine,
        pendingCloseTracker: PendingCloseTracker
    ) {
        self.state = state
        self.identity = identity
        self.transitions = transitions
        self.placement = placement
        self.pendingCloseTracker = pendingCloseTracker
    }

    /// 창을 특정할 수 없는 관측은 기존 창 기록과 순서를 보존.
    @discardableResult
    func process(_ observation: SystemObservation) -> ProcessedObservation? {
        let snapshot = state.snapshot
        let identityDecision = identity.identify(observation: observation, snapshot: snapshot)
        guard identityDecision.kind != .ambiguous else { return nil }

        var lifecycleDecision = transitions.transition(
            identity: identityDecision,
            observation: observation,
            snapshot: snapshot
        )
        // 닫기 요청으로 설명되는 소멸만 일반 소멸에서 닫기 상태로 변경.
        if pendingCloseTracker.consumeClosedPending(windowID: identityDecision.windowID, observation: observation) {
            lifecycleDecision = LifecycleDecision(
                windowID: identityDecision.windowID,
                newStatus: .closedPending,
                requests: lifecycleDecision.requests,
                observedAt: lifecycleDecision.observedAt
            )
        }
        let placementResult: PlacementResult
        if shouldRecomputePlacement(
            observation: observation,
            lifecycle: lifecycleDecision,
            snapshot: snapshot
        ) {
            placementResult = placement.place(snapshot: snapshot, lifecycle: lifecycleDecision)
        } else {
            placementResult = PlacementResult(orderedWindowIDs: snapshot.orderedWindowIDs)
        }

        let update = StateUpdate(
            windowID: lifecycleDecision.windowID,
            windowRecord: makeWindowRecord(
                observation: observation,
                identity: identityDecision,
                lifecycle: lifecycleDecision
            ),
            orderedWindowIDs: placementResult.orderedWindowIDs
        )
        state.commit(update)
        // 닫기 반영 후 같은 이름의 새 창이 이전 식별자를 재사용하지 않도록 기억 해제.
        if lifecycleDecision.newStatus == .closedPending {
            identity.retire(windowID: lifecycleDecision.windowID)
        }
        return ProcessedObservation(
            observation: observation,
            identity: identityDecision,
            lifecycle: lifecycleDecision
        )
    }

    /// 새 창·상태 전이에는 순서를 계산하고, 기존 창의 제목만 바뀌면 순서를 유지.
    private func shouldRecomputePlacement(
        observation: SystemObservation,
        lifecycle: LifecycleDecision,
        snapshot: DockSnapshot
    ) -> Bool {
        let wasTracked = snapshot.orderedWindowIDs.contains(lifecycle.windowID)
        let previousStatus = snapshot.windows[lifecycle.windowID]?.status

        if wasTracked == false {
            return true
        }

        if previousStatus != lifecycle.newStatus {
            return true
        }

        switch observation.kind {
        case .appeared, .restored, .unhidden, .minimized, .hidden, .disappeared:
            return true
        case .titleChanged, .unchanged:
            return false
        }
    }

    /// 닫힌 창과 처음 본 소멸 사건은 기록하지 않고 누락된 필드는 이전 관측으로 보완.
    private func makeWindowRecord(
        observation: SystemObservation,
        identity: IdentityDecision,
        lifecycle: LifecycleDecision
    ) -> WindowRecord? {
        let existing = state.snapshot.windows[lifecycle.windowID]
        if lifecycle.newStatus == .closedPending {
            return nil
        }
        if lifecycle.newStatus == .disappeared, existing == nil {
            return nil
        }

        let title = observation.title ?? existing?.title ?? observation.appName ?? identity.reason
        let appRawValue = observation.bundleIdentifier ?? existing?.appID.rawValue ?? "pid-\(observation.pid)"

        return WindowRecord(
            id: lifecycle.windowID,
            appID: AppID(rawValue: appRawValue),
            pid: observation.pid,
            bundleIdentifier: observation.bundleIdentifier ?? existing?.bundleIdentifier,
            title: title,
            bounds: observation.bounds ?? existing?.bounds,
            status: lifecycle.newStatus
        )
    }
}
