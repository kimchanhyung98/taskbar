import Foundation
import os

enum BadgeAttentionPhase: Equatable {
    case pulsing(startedAt: Date)
    case held

    static let pulsePeriod: TimeInterval = 0.8
    static let pulseDuration = 2 * pulsePeriod
}

/// 표시 중인 작업표시줄의 앱을 순환하며 시스템 Dock의 배지 변경을 전달.
@MainActor
final class BadgeStore: ObservableObject {
    @Published private(set) var badgesByBundleID: [String: String] = [:]
    @Published private(set) var attentionByBundleID: [String: BadgeAttentionPhase] = [:]

    private let reader: any DockBadgeReading
    private let targetedEnabled: Bool
    private let pauseEnabled: Bool
    private let uptimeProvider: () -> TimeInterval
    private var timer: Timer?
    private var isStarted = false
    private var isReading = false
    private var itemCache: DockItemCache?
    private var cacheCapturedAt: TimeInterval = 0
    private var pathToBundleID: [String: String] = [:]
    private var rewalkRequested = false
    private var runningIDs: Set<String> = []
    private var displayedBySurface: [String: Set<String>] = [:]
    private var visibleSurfaces: Set<String> = []
    private var readableIDs: [String] = []
    private var lastSampledID: String?
    private var readGeneration: UInt = 0
    private var attentionEnabled = false
    private var reduceMotion = false
    private var frontmostBundleID: String?
    // 빈 배지를 실제로 관찰한 경우도 기준값에 포함한다. 값 자체는 badgesByBundleID에 있다.
    private var sampledAttentionIDs: Set<String> = []
    private var pendingAttentionIDs: Set<String> = []
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "Badge")

    init(
        reader: any DockBadgeReading = DockBadgeReader(),
        targetedEnabled: Bool = DebugSwitch.badgeTargeted.isEnabled(in: ProcessInfo.processInfo.environment),
        pauseEnabled: Bool = DebugSwitch.badgePause.isEnabled(in: ProcessInfo.processInfo.environment),
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.reader = reader
        self.targetedEnabled = targetedEnabled
        self.pauseEnabled = pauseEnabled
        self.uptimeProvider = uptimeProvider
    }

    /// 대상이 있으면 즉시 읽고, 없으면 타이머를 만들지 않은 채 대기.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        reconcileTimerState()
    }

    /// 예약 조회를 멈추고 읽기 세대를 바꿔 이미 진행 중인 결과도 폐기.
    func stop() {
        isStarted = false
        readGeneration &+= 1
        resetAttention()
        itemCache = nil
        timer?.invalidate()
        timer = nil
    }

    func setAttentionEnabled(_ enabled: Bool) {
        guard attentionEnabled != enabled else { return }
        attentionEnabled = enabled
        resetAttention()
    }

    private func resetAttention() {
        sampledAttentionIDs.removeAll()
        pendingAttentionIDs.removeAll()
        if !attentionByBundleID.isEmpty { attentionByBundleID = [:] }
    }

    func acknowledgeActivation(of bundleID: String?) {
        if frontmostBundleID != bundleID {
            // 조회 사이에 확인한 알림과 전환 도중 읽은 값을 다음 조회에서 다시 강조하지 않는다.
            if let previous = frontmostBundleID {
                pendingAttentionIDs.remove(previous)
                sampledAttentionIDs.remove(previous)
            }
            if let bundleID {
                pendingAttentionIDs.remove(bundleID)
                sampledAttentionIDs.remove(bundleID)
            }
            frontmostBundleID = bundleID
        }
        if let bundleID, attentionByBundleID[bundleID] != nil {
            attentionByBundleID.removeValue(forKey: bundleID)
        }
    }

    func setReduceMotion(_ enabled: Bool) {
        reduceMotion = enabled
        if enabled && attentionByBundleID.values.contains(where: { $0 != .held }) {
            attentionByBundleID = attentionByBundleID.mapValues { _ in .held }
        }
    }

    /// 실행 앱 변경을 반영하여 종료한 앱의 배지와 조회 대상 제거.
    func setRunningBundleIDs(_ ids: Set<String>) {
        guard ids != runningIDs else { return }
        runningIDs = ids
        reconcileTargets()
    }

    /// 화면별 표시 앱을 보관해 여러 작업표시줄에 나타난 앱의 조회 중복 방지.
    func setDisplayedBundleIDs(_ ids: Set<String>, for surface: String) {
        guard ids != displayedBySurface[surface] else { return }
        displayedBySurface[surface] = ids
        reconcileTargets()
    }

    /// 제거한 화면에만 남아 있던 앱을 표시 대상에서 제외.
    func removeSurface(_ surface: String) {
        guard displayedBySurface.removeValue(forKey: surface) != nil else { return }
        reconcileTargets()
    }

    /// 숨겨진 화면의 배지는 유지하면서 실제 조회는 보이는 화면으로 제한.
    func setVisibleSurfaces(_ surfaces: Set<String>) {
        guard surfaces != visibleSurfaces else { return }
        visibleSurfaces = surfaces
        reconcileTargets()
    }

    /// 표시 앱과 실행 앱의 교집합을 정렬하고 대상 변경 전의 읽기 결과 무효화.
    private func reconcileTargets() {
        // 진단용 전체 조회는 화면·실행 앱 필터를 적용하지 않음.
        guard targetedEnabled else { return }
        var displayed: Set<String> = []
        var visible: Set<String> = []
        for (surface, ids) in displayedBySurface {
            displayed.formUnion(ids)
            if visibleSurfaces.contains(surface) { visible.formUnion(ids) }
        }
        // 숨긴 표면의 배지는 다시 나타날 때까지 보관하고, 종료하거나 모든 표면에서 빠진 앱은 바로 제거.
        publishIfChanged(badgesByBundleID.filter { displayed.contains($0.key) && runningIDs.contains($0.key) })
        let remainingAttention = attentionByBundleID.filter {
            displayed.contains($0.key) && runningIDs.contains($0.key)
        }
        if remainingAttention.count != attentionByBundleID.count { attentionByBundleID = remainingAttention }
        let next = visible.intersection(runningIDs).filter { !$0.isEmpty }.sorted()
        guard next != readableIDs else { return }

        sampledAttentionIDs.formIntersection(next)
        if let itemCache {
            let added = Set(next).subtracting(readableIDs)
            if added.contains(where: { itemCache.elementsByBundleID[$0] == nil }) { rewalkRequested = true }
        }
        readableIDs = next
        readGeneration &+= 1
        reconcileTimerState()
    }

    /// 조회 대상이 없으면 정지하고 복귀 시 0.5초를 기다리지 않고 즉시 읽기.
    private func reconcileTimerState() {
        guard isStarted else { return }
        if targetedEnabled && pauseEnabled && readableIDs.isEmpty {
            timer?.invalidate()
            timer = nil
        } else if timer == nil {
            timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
                _ = self?.scheduleRead()
            }
            timer?.tolerance = 0.05
            readOnce()
        }
    }

    deinit {
        timer?.invalidate()
    }

    /// 타이머가 이미 예약한 작업도 메인 액터 진입 시 저장소의 실행 여부 재확인.
    private nonisolated func scheduleRead() -> Task<Void, Never> {
        Task { @MainActor [weak self] in
            guard let self, self.isStarted else { return }
            self.readOnce()
        }
    }

    /// 겹친 조회를 건너뛰고 최대 4개 대상의 캐시 갱신 또는 직접 조회 결정.
    private func readOnce() {
        guard !isReading else { return }  // 이전 조회가 끝나지 않았으면 이번 차례 생략.
        guard targetedEnabled else {
            performLegacyRead()
            return
        }
        let batch = BadgeReadPlan.nextBatch(in: readableIDs, after: lastSampledID)
        pendingAttentionIDs = attentionEnabled ? Set(batch) : []
        let verdict = BadgeReadPlan.verdict(
            .init(
                bundleIDs: batch,
                taskbarVisible: !visibleSurfaces.isEmpty,
                hasCache: itemCache != nil,
                cacheAgeSeconds: uptimeProvider() - cacheCapturedAt,
                rewalkRequested: rewalkRequested
            )
        )
        switch verdict {
        case .pause: return
        case .fullWalk:
            performFullWalk(bundleIDs: batch)
        case .targeted(let ids):
            guard let itemCache else { return }
            performTargetedRead(cache: itemCache, bundleIDs: ids)
        }
        lastSampledID = batch.last
    }

    /// Dock 타일 캐시를 다시 만들되 이번 차례의 배지만 기존 결과에 병합.
    private func performFullWalk(bundleIDs: [String]) {
        isReading = true
        // 조회 중 새 대상이 추가되면 재탐색 요청을 다시 설정할 수 있도록 먼저 해제.
        rewalkRequested = false
        let generation = readGeneration
        let reader = reader
        let pathMap = pathToBundleID
        Task.detached { [weak self] in
            let outcome = reader.fullWalk(previousPathMap: pathMap, statusBundleIDs: Set(bundleIDs))
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isReading = false
                defer { self.pendingAttentionIDs.removeAll() }
                // 대상 변경·정지 이전의 결과는 현재 목록과 캐시를 덮어쓸 수 없음.
                guard self.readGeneration == generation else {
                    self.rewalkRequested = true
                    return
                }
                if self.itemCache?.dockPID != outcome.cache?.dockPID {
                    self.sampledAttentionIDs.removeAll()
                }
                self.itemCache = outcome.cache
                self.cacheCapturedAt = self.uptimeProvider()
                self.pathToBundleID = outcome.pathToBundleID
                if let cache = outcome.cache {
                    if !self.sampledAttentionIDs.isEmpty {
                        self.sampledAttentionIDs.formIntersection(cache.elementsByBundleID.keys)
                    }
                    self.mergeSample(outcome.badges, bundleIDs: bundleIDs, cache: cache)
                } else {
                    self.sampledAttentionIDs.removeAll()
                }
            }
        }
    }

    /// 캐시 타일에서 이번 차례만 읽고 캐시가 무효이면 직전 배지 유지.
    private func performTargetedRead(cache: DockItemCache, bundleIDs: [String]) {
        isReading = true
        let reader = reader
        let previous = badgesByBundleID
        let generation = readGeneration
        Task.detached { [weak self] in
            let outcome = reader.targetedRead(
                cache: cache,
                bundleIDs: bundleIDs,
                previousBadges: previous
            )
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isReading = false
                defer { self.pendingAttentionIDs.removeAll() }
                guard self.readGeneration == generation else { return }
                switch outcome {
                case .ok(let badges):
                    self.mergeSample(badges, bundleIDs: bundleIDs, cache: cache)
                case .cacheInvalid:
                    // 일시적인 읽기 실패로 배지가 사라지지 않도록 다음 차례에 전체 재탐색.
                    self.rewalkRequested = true
                    self.sampledAttentionIDs.removeAll()
                }
            }
        }
    }

    /// DOCK_BADGE_TARGETED=0 진단 경로. 화면 필터 없이 전체 Dock 배지 조회.
    private func performLegacyRead() {
        isReading = true
        let generation = readGeneration
        let reader = reader
        Task.detached { [weak self] in
            let badges = reader.readBadges()
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.isReading = false
                guard self.readGeneration == generation else { return }
                self.publishIfChanged(badges)
            }
        }
    }

    /// 찾은 타일의 배지와 강조만 갱신한다. 타일이 없으면 마지막으로 확인한 값을 유지한다.
    private func mergeSample(_ sample: [String: String], bundleIDs: [String], cache: DockItemCache) {
        var badges = badgesByBundleID
        for id in bundleIDs where cache.elementsByBundleID[id] != nil {
            if pendingAttentionIDs.contains(id) {
                updateAttention(for: id, previous: badges[id], current: sample[id])
            }
            badges[id] = sample[id]
        }
        publishIfChanged(badges)
    }

    /// 첫 조회는 기준값으로 사용. 이후 백그라운드 앱의 배지가 새로 생기거나 숫자가 늘 때만 강조.
    private func updateAttention(for id: String, previous: String?, current: String?) {
        let firstSample = sampledAttentionIDs.insert(id).inserted
        guard let current else {
            if attentionByBundleID[id] != nil { attentionByBundleID.removeValue(forKey: id) }
            return
        }
        guard !firstSample, current != previous, id != frontmostBundleID, attentionByBundleID[id] == nil,
            Self.isNewActivity(previous: previous, current: current)
        else { return }
        if reduceMotion {
            attentionByBundleID[id] = .held
            return
        }
        let phase = BadgeAttentionPhase.pulsing(startedAt: Date())
        attentionByBundleID[id] = phase
        DispatchQueue.main.asyncAfter(deadline: .now() + BadgeAttentionPhase.pulseDuration) { [weak self] in
            guard let self, self.attentionByBundleID[id] == phase else { return }
            self.attentionByBundleID[id] = .held
        }
    }

    private static func isNewActivity(previous: String?, current: String) -> Bool {
        if current == "•" { return previous == nil }
        func positiveCount(_ value: String) -> UInt? {
            guard value.utf8.allSatisfy({ (48...57).contains($0) }), let count = UInt(value), count > 0 else {
                return nil
            }
            return count
        }
        guard let next = positiveCount(current) else { return false }
        guard let previous else { return true }
        guard let old = positiveCount(previous) else { return false }
        return next > old
    }

    /// 결과가 달라질 때만 게시와 진단 로그 기록.
    private func publishIfChanged(_ badges: [String: String]) {
        guard badges != badgesByBundleID else { return }
        badgesByBundleID = badges
        logger.info(
            "badges-changed \(badges.map { "\($0.key)=\($0.value)" }.sorted().joined(separator: " "), privacy: .public)"
        )
    }

    #if DEBUG
    func readOnceForTesting() {
        readOnce()
    }

    func scheduleReadForTesting() -> Task<Void, Never> {
        scheduleRead()
    }

    var isReadingForTesting: Bool { isReading }
    var isTimerRunningForTesting: Bool { timer != nil }
    #endif
}
