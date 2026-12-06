import Foundation

/// 화면별 초기 설정을 한 번 적용하고, 여러 화면 중 UUID가 누락되면 구성을 다시 조회. 패널 생성은 호출자가 담당.
@MainActor
final class TaskbarPerDisplaySeedController {
    typealias ScheduleAfter = (
        _ delay: TimeInterval,
        _ action: @escaping () -> Void
    ) -> DispatchWorkItem

    private static let retryDelays: [TimeInterval] = [0.5, 2.0]

    private let snapshotProvider: @MainActor () -> ScreenTopologySnapshot
    private let isSeedPending: () -> Bool
    private let hasStoredPlacementChoice: () -> Bool
    private let applySnapshot: (ScreenTopologySnapshot) -> Void
    private let applySeed: () -> Void
    private let consumeWithoutSeeding: () -> Void
    private let onRetrySnapshotChange: (ScreenTopologySnapshot) -> Void
    private let scheduleAfter: ScheduleAfter

    private var retryGeneration = 0
    private var retryWorkItems: [DispatchWorkItem] = []
    private var lastSnapshot: ScreenTopologySnapshot?

    init(
        snapshotProvider: @escaping @MainActor () -> ScreenTopologySnapshot,
        isSeedPending: @escaping () -> Bool,
        hasStoredPlacementChoice: @escaping () -> Bool,
        applySnapshot: @escaping (ScreenTopologySnapshot) -> Void,
        applySeed: @escaping () -> Void,
        consumeWithoutSeeding: @escaping () -> Void,
        onRetrySnapshotChange: @escaping (ScreenTopologySnapshot) -> Void,
        scheduleAfter: @escaping ScheduleAfter
    ) {
        self.snapshotProvider = snapshotProvider
        self.isSeedPending = isSeedPending
        self.hasStoredPlacementChoice = hasStoredPlacementChoice
        self.applySnapshot = applySnapshot
        self.applySeed = applySeed
        self.consumeWithoutSeeding = consumeWithoutSeeding
        self.onRetrySnapshotChange = onRetrySnapshotChange
        self.scheduleAfter = scheduleAfter
    }

    /// 이전 재조회를 무효화하고 현재 구성에 초기 설정을 적용한 뒤 패널 재구성용 스냅샷 반환.
    func prepareForTopologyChange() -> ScreenTopologySnapshot {
        cancelRetries()
        let snapshot = refreshedSnapshot()
        applyDecision(for: snapshot)
        if needsUUIDRetry(snapshot) {
            scheduleRetries(for: retryGeneration)
        }
        return snapshot
    }

    /// 화면 감시를 끝내며 해당 구성에 예약한 재조회 무효화.
    func cancel() {
        cancelRetries()
    }

    /// 한 번 읽은 화면 목록을 저장하고 구성 변경 처리에도 같은 값 전달.
    private func refreshedSnapshot() -> ScreenTopologySnapshot {
        let snapshot = snapshotProvider()
        lastSnapshot = snapshot
        applySnapshot(snapshot)
        return snapshot
    }

    /// 새 설치의 대기 상태와 저장된 사용자 선택을 기준으로 초기 설정 적용 여부 결정.
    private func applyDecision(for snapshot: ScreenTopologySnapshot) {
        let outcome = TaskbarPerDisplaySeed.evaluate(
            isSeedPending: isSeedPending(),
            hasStoredPlacementChoice: hasStoredPlacementChoice(),
            identifiedDisplayCount: snapshot.identifiedDisplayUUIDs.count
        )
        switch outcome {
        case .seedPerDisplay:
            applySeed()
        case .consumeWithoutSeeding:
            consumeWithoutSeeding()
        case .wait, .inert:
            break
        }
    }

    /// 물리 화면이 둘 이상이며 일부 UUID가 누락됐을 때만 재조회.
    private func needsUUIDRetry(_ snapshot: ScreenTopologySnapshot) -> Bool {
        snapshot.physicalDisplayCount >= 2
            && snapshot.identifiedDisplayUUIDs.count < snapshot.physicalDisplayCount
    }

    /// 일시적 UUID 누락은 0.5초·2초 후 다시 조회.
    private func scheduleRetries(for generation: Int) {
        retryWorkItems = Self.retryDelays.map { delay in
            scheduleAfter(delay) { [weak self] in
                MainActor.assumeIsolated {
                    self?.retryFired(generation: generation)
                }
            }
        }
    }

    /// 같은 구성 세대의 재조회만 반영하며 결과가 달라질 때만 패널에 통지.
    private func retryFired(generation: Int) {
        guard generation == retryGeneration else { return }
        let previous = lastSnapshot
        let snapshot = refreshedSnapshot()
        applyDecision(for: snapshot)
        if !needsUUIDRetry(snapshot) { cancelRetries() }
        if snapshot != previous {
            onRetrySnapshotChange(snapshot)
        }
    }

    /// 이미 실행 대기 중인 콜백도 선별할 수 있도록 세대를 올린 뒤 타이머 취소.
    private func cancelRetries() {
        retryGeneration &+= 1
        for item in retryWorkItems { item.cancel() }
        retryWorkItems = []
    }
}
