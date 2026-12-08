import AppKit
import Combine
import Foundation
import os

/// 마지막 창이 닫혀도 고정 아이콘의 실행·숨김 상태를 유지하는 일반 앱 프로세스 저장소.
/// 창 목록은 AppTracker만 소유하며 이 저장소는 창 스냅샷을 읽거나 수정하지 않음.
@MainActor
final class RunningApplicationStore: ObservableObject {
    @Published private(set) var runningBundleIDs: Set<String> = []
    @Published private(set) var hiddenBundleIDs: Set<String> = []

    typealias ProcessGeneration = RunningStateSweepDecision.Generation

    private struct ProcessIdentity: Equatable {
        let generation: ProcessGeneration
        let bundleID: String
    }

    private struct ProcessState: Equatable {
        let identity: ProcessIdentity
        let bundleID: String
        var isHidden: Bool
    }

    private struct PolicyRecheck {
        let identity: ProcessIdentity
        let token: UUID
        var application: NSRunningApplication
        var removeTrackedOnNextNonRegularConfirmation: Bool
        let task: Task<Void, Never>
    }

    private struct TerminationRecheck {
        let generation: ProcessGeneration
        let token: UUID
        let task: Task<Void, Never>
    }

    /// workspace 알림 없이 .prohibited·.accessory로 바뀌는 프로세스의 실행 정책 관측.
    /// Books 종료나 메뉴 막대 앱의 설정 창 닫기에서도 실행 표시를 갱신할 수 있도록 KVO 사용.
    /// 관측 객체를 강하게 유지하고 먼저 KVO를 해제해 관측 중 객체 소멸에 따른 충돌 방지.
    private final class PolicyObservation {
        let identity: ProcessIdentity
        let application: NSRunningApplication
        let observation: NSKeyValueObservation

        init(identity: ProcessIdentity, application: NSRunningApplication, observation: NSKeyValueObservation) {
            self.identity = identity
            self.application = application
            self.observation = observation
        }

        deinit {
            observation.invalidate()
        }
    }

    /// 알림 이후 누적 0.2·0.5·1·2·4·8·12·20초에 재확인하는 상대 대기 시간.
    /// 마지막 기한은 앱 실행 세션이 실행 중 표시를 해제하는 20초 제한과 일치.
    private static let policyRecheckSleepNanoseconds: [UInt64] = [
        200_000_000,
        300_000_000,
        500_000_000,
        1_000_000_000,
        2_000_000_000,
        4_000_000_000,
        4_000_000_000,
        8_000_000_000,
    ]

    /// 종료 알림 이후 누적 0.05·0.15·0.5·1·2초에 생존 여부 재확인.
    private static let terminationRecheckSleepNanoseconds: [UInt64] = [
        50_000_000,
        100_000_000,
        350_000_000,
        500_000_000,
        1_000_000_000,
    ]
    private static let terminationSlowRecheckNanoseconds: UInt64 = 5_000_000_000
    private static let workspaceSweepInterval: TimeInterval = 2.0

    private let workspace: NSWorkspace
    private let onActivation: ((String?) -> Void)?
    private let generationProvider: (pid_t) -> ProcessGeneration?
    private let workspaceObservationProvider: (() -> [RunningStateSweepDecision.Observation])?
    private let uptimeProvider: () -> TimeInterval
    private var processesByPID: [pid_t: ProcessState] = [:]
    private var policyObservationsByPID: [pid_t: PolicyObservation] = [:]
    private var policyRechecksByPID: [pid_t: PolicyRecheck] = [:]
    private var terminationRechecksByPID: [pid_t: TerminationRecheck] = [:]
    private var observers: [NSObjectProtocol] = []
    private var pendingWorkspaceSweepTask: Task<Void, Never>?
    private var lastWorkspaceSweepAt: TimeInterval?
    private var isStarted = false
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "running-state")

    init(
        workspace: NSWorkspace = .shared,
        generationProvider: ((pid_t) -> ProcessGeneration?)? = nil,
        workspaceObservationProvider: (() -> [RunningStateSweepDecision.Observation])? = nil,
        uptimeProvider: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        onActivation: ((String?) -> Void)? = nil
    ) {
        self.workspace = workspace
        self.onActivation = onActivation
        self.generationProvider =
            generationProvider ?? { pid in
                guard ProcessLiveness.isAlive(pid: pid),
                    let startTime = ProcessLiveness.startTime(pid: pid)
                else { return nil }
                return ProcessGeneration(
                    pid: pid,
                    startTimeSeconds: Int64(startTime.tv_sec),
                    startTimeMicroseconds: Int64(startTime.tv_usec)
                )
            }
        self.workspaceObservationProvider = workspaceObservationProvider
        self.uptimeProvider = uptimeProvider
    }

    deinit {
        for recheck in policyRechecksByPID.values {
            recheck.task.cancel()
        }
        for recheck in terminationRechecksByPID.values {
            recheck.task.cancel()
        }
        pendingWorkspaceSweepTask?.cancel()
        for observer in observers {
            workspace.notificationCenter.removeObserver(observer)
        }
    }

    /// 알림을 한 번 구독하고 현재 일반 앱 프로세스로 초기 실행 상태 구성.
    func start() {
        guard !isStarted else { return }
        isStarted = true
        subscribeWorkspaceNotifications()
        onActivation?(workspace.frontmostApplication?.bundleIdentifier)
        if workspaceObservationProvider == nil {
            seedRunningApplications()
        } else {
            reconcileWithWorkspace()
        }
    }

    /// 알림·재확인 작업·KVO를 해제하고 실행·숨김 집합을 비운 상태 게시.
    func stop() {
        guard isStarted else { return }
        isStarted = false
        for observer in observers {
            workspace.notificationCenter.removeObserver(observer)
        }
        observers.removeAll()
        cancelAllPolicyRechecks()
        cancelAllTerminationRechecks()
        pendingWorkspaceSweepTask?.cancel()
        pendingWorkspaceSweepTask = nil
        lastWorkspaceSweepAt = nil
        processesByPID.removeAll()
        publishProjection()
    }

    func isRunning(_ bundleID: String) -> Bool {
        runningBundleIDs.contains(bundleID)
    }

    func isHidden(_ bundleID: String) -> Bool {
        hiddenBundleIDs.contains(bundleID)
    }

    /// workspace의 초기 프로세스를 수집한 뒤 한 번만 게시해 부분 목록 노출 방지.
    private func seedRunningApplications() {
        processesByPID.removeAll()
        for application in workspace.runningApplications {
            handleAdmissionCandidate(application, publishImmediately: false)
        }
        publishProjection()
    }

    /// 앱 알림은 대상 상태를 즉시 반영하고 깨우기·세션 복귀는 전체 재조정 요청.
    private func subscribeWorkspaceNotifications() {
        let notificationCenter = workspace.notificationCenter

        observers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let application = Self.application(from: notification) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.handleAdmissionCandidate(application)
                    self.requestWorkspaceSweep()
                }
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let application = Self.application(from: notification) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.onActivation?(application.bundleIdentifier)
                    self.handleAdmissionCandidate(application)
                    self.requestWorkspaceSweep()
                }
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didTerminateApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let application = Self.application(from: notification) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.handleTermination(application)
                    self.publishProjection()
                    self.requestWorkspaceSweep()
                }
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didHideApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let application = Self.application(from: notification) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.update(application, isHidden: true)
                    self.publishProjection()
                }
            }
        )

        observers.append(
            notificationCenter.addObserver(
                forName: NSWorkspace.didUnhideApplicationNotification,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                guard let application = Self.application(from: notification) else { return }
                Task { @MainActor [weak self] in
                    guard let self, self.isStarted else { return }
                    self.update(application, isHidden: false)
                    self.publishProjection()
                }
            }
        )

        for name in [NSWorkspace.didWakeNotification, NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(
                notificationCenter.addObserver(
                    forName: name,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor [weak self] in
                        guard let self, self.isStarted else { return }
                        self.onActivation?(self.workspace.frontmostApplication?.bundleIdentifier)
                        self.requestWorkspaceSweep(force: true)
                    }
                }
            )
        }
    }

    /// 일반 앱은 즉시 등록하고 실행 정책이 아직 안정되지 않은 앱은 제한된 재확인 예약.
    private func handleAdmissionCandidate(
        _ application: NSRunningApplication,
        publishImmediately: Bool = true
    ) {
        if upsert(application) {
            cancelPolicyRecheck(forPID: application.processIdentifier)
            if publishImmediately {
                publishProjection()
            }
            return
        }

        guard application.activationPolicy != .regular,
            let identity = processIdentity(for: application)
        else { return }
        let removedStaleProcess = evictStaleProcessState(for: identity)
        schedulePolicyRechecks(for: application, identity: identity)
        if removedStaleProcess, publishImmediately {
            publishProjection()
        }
    }

    /// 일반 앱의 현재 프로세스 세대를 확인한 뒤 숨김 상태와 KVO를 함께 갱신.
    @discardableResult
    private func upsert(
        _ application: NSRunningApplication,
        expectedIdentity: ProcessIdentity? = nil
    ) -> Bool {
        guard application.activationPolicy == .regular,
            let identity = processIdentity(for: application),
            expectedIdentity == nil || expectedIdentity == identity
        else { return false }
        evictStaleProcessState(for: identity)
        cancelTerminationRecheck(forPID: application.processIdentifier)
        processesByPID[application.processIdentifier] = ProcessState(
            identity: identity,
            bundleID: identity.bundleID,
            isHidden: application.isHidden
        )
        observePolicy(of: application, identity: identity)
        return true
    }

    /// 같은 PID가 새 프로세스로 재사용되면 이전 세대의 실행 상태 제거.
    @discardableResult
    private func evictStaleProcessState(for identity: ProcessIdentity) -> Bool {
        let pid = identity.generation.pid
        guard let state = processesByPID[pid],
            state.identity.generation != identity.generation
        else { return false }
        processesByPID.removeValue(forKey: pid)
        return true
    }

    /// 숨김 알림은 같은 프로세스 세대에만 적용하고 일반 앱 자격이 없으면 추적에서 제외.
    private func update(_ application: NSRunningApplication, isHidden: Bool) {
        let pid = application.processIdentifier
        guard application.activationPolicy == .regular,
            let identity = processIdentity(for: application)
        else {
            processesByPID.removeValue(forKey: pid)
            return
        }

        if var state = processesByPID[pid] {
            guard state.identity == identity else { return }
            state.isHidden = isHidden
            processesByPID[pid] = state
            return
        }
        processesByPID[pid] = ProcessState(
            identity: identity,
            bundleID: identity.bundleID,
            isHidden: isHidden
        )
        observePolicy(of: application, identity: identity)
    }

    /// 종료 알림보다 POSIX 생존 확인을 우선하여 같은 세대가 남아 있으면 종료 재확인 예약.
    private func handleTermination(_ application: NSRunningApplication) {
        let pid = application.processIdentifier
        let currentGeneration = processGeneration(pid: pid)

        // 실제 프로세스가 사라졌으면 남은 정책·종료 재확인도 즉시 해제.
        guard let currentGeneration else {
            processesByPID.removeValue(forKey: pid)
            cancelPolicyRecheck(forPID: pid)
            cancelTerminationRecheck(forPID: pid)
            return
        }

        if let state = processesByPID[pid], state.identity.generation != currentGeneration {
            processesByPID.removeValue(forKey: pid)
        }

        if let recheck = policyRechecksByPID[pid],
            recheck.identity.generation != currentGeneration || recheck.application === application
        {
            cancelPolicyRecheck(forPID: pid)
        }

        guard processesByPID[pid]?.identity.generation == currentGeneration else {
            cancelTerminationRecheck(forPID: pid)
            return
        }
        scheduleTerminationRechecks(pid: pid, generation: currentGeneration)
    }

    /// 같은 세대의 재요청은 기존 기한을 유지하고 관측 객체·제거 필요 여부만 갱신.
    private func schedulePolicyRechecks(
        for application: NSRunningApplication,
        identity: ProcessIdentity,
        removeTrackedOnNextNonRegularConfirmation: Bool = false
    ) {
        let pid = identity.generation.pid
        if !removeTrackedOnNextNonRegularConfirmation {
            cancelTerminationRecheck(forPID: pid)
        }
        if var existing = policyRechecksByPID[pid], existing.identity == identity {
            existing.application = application
            existing.removeTrackedOnNextNonRegularConfirmation =
                existing.removeTrackedOnNextNonRegularConfirmation
                || removeTrackedOnNextNonRegularConfirmation
            policyRechecksByPID[pid] = existing
            return
        }

        cancelPolicyRecheck(forPID: pid)
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            for sleepNanoseconds in Self.policyRecheckSleepNanoseconds {
                do {
                    try await Task.sleep(nanoseconds: sleepNanoseconds)
                } catch {
                    return
                }

                guard let self else { return }
                guard self.recheckPolicy(identity: identity, token: token) else { return }
            }
            self?.cancelPolicyRecheck(forPID: pid, token: token)
        }
        policyRechecksByPID[pid] = PolicyRecheck(
            identity: identity,
            token: token,
            application: application,
            removeTrackedOnNextNonRegularConfirmation: removeTrackedOnNextNonRegularConfirmation,
            task: task
        )
    }

    /// 실행 중 상태·작업 토큰·프로세스 세대·번들이 모두 일치할 때만 정책 재확인 계속.
    private func recheckPolicy(identity: ProcessIdentity, token: UUID) -> Bool {
        let pid = identity.generation.pid
        guard isStarted,
            let recheck = policyRechecksByPID[pid],
            recheck.token == token,
            recheck.identity == identity,
            processGeneration(pid: pid) == identity.generation,
            recheck.application.processIdentifier == pid,
            recheck.application.bundleIdentifier == identity.bundleID
        else {
            cancelPolicyRecheck(forPID: pid, token: token)
            return false
        }

        // 한 번 비일반 앱으로 관측된 기존 추적 앱은 다음 확인에서도 같을 때만 제거.
        guard recheck.application.activationPolicy == .regular else {
            if recheck.removeTrackedOnNextNonRegularConfirmation {
                confirmNonRegular(
                    pid: pid,
                    generation: identity.generation,
                    bundleID: identity.bundleID
                )
                if var current = policyRechecksByPID[pid], current.token == token {
                    current.removeTrackedOnNextNonRegularConfirmation = false
                    policyRechecksByPID[pid] = current
                }
            }
            return true
        }
        guard upsert(recheck.application, expectedIdentity: identity) else {
            cancelPolicyRecheck(forPID: pid, token: token)
            return false
        }

        cancelPolicyRecheck(forPID: pid, token: token)
        publishProjection()
        return false
    }

    /// 같은 세대의 종료 확인은 중복하지 않고 2초 이후에도 남아 있으면 5초 간격으로 계속 확인.
    private func scheduleTerminationRechecks(pid: pid_t, generation: ProcessGeneration) {
        if terminationRechecksByPID[pid]?.generation == generation { return }

        cancelTerminationRecheck(forPID: pid)
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            for sleepNanoseconds in Self.terminationRecheckSleepNanoseconds {
                do {
                    try await Task.sleep(nanoseconds: sleepNanoseconds)
                } catch {
                    return
                }

                guard let self else { return }
                guard self.recheckTermination(generation: generation, token: token) else { return }
            }
            // 종료 알림이 실제 소멸보다 먼저 올 수 있으므로 같은 세대가 사라질 때까지 저빈도 확인 유지.
            while !Task.isCancelled {
                do {
                    try await Task.sleep(nanoseconds: Self.terminationSlowRecheckNanoseconds)
                } catch {
                    return
                }
                guard let self else { return }
                guard self.recheckTermination(generation: generation, token: token) else { return }
            }
        }
        terminationRechecksByPID[pid] = TerminationRecheck(
            generation: generation,
            token: token,
            task: task
        )
    }

    /// 현재 토큰의 프로세스 세대가 살아 있는 동안만 종료 재확인 계속.
    private func recheckTermination(generation: ProcessGeneration, token: UUID) -> Bool {
        let pid = generation.pid
        guard isStarted,
            let recheck = terminationRechecksByPID[pid],
            recheck.token == token,
            recheck.generation == generation
        else {
            cancelTerminationRecheck(forPID: pid, token: token)
            return false
        }

        guard processGeneration(pid: pid) == generation else {
            if processesByPID[pid]?.identity.generation == generation {
                processesByPID.removeValue(forKey: pid)
                publishProjection()
            }
            cancelTerminationRecheck(forPID: pid, token: token)
            return false
        }
        return true
    }

    /// 빈 번들 ID를 제외하고 현재 프로세스 세대와 앱 정체성을 함께 구성.
    private func processIdentity(for application: NSRunningApplication) -> ProcessIdentity? {
        guard let bundleID = application.bundleIdentifier, !bundleID.isEmpty,
            let generation = processGeneration(pid: application.processIdentifier)
        else { return nil }
        return ProcessIdentity(generation: generation, bundleID: bundleID)
    }

    private func processGeneration(pid: pid_t) -> ProcessGeneration? {
        generationProvider(pid)
    }

    /// 일반 알림의 전체 조정은 2초 간격으로 병합하고 알림 누락이 가능한 깨우기·세션 복귀는 즉시 실행.
    private func requestWorkspaceSweep(force: Bool = false) {
        guard isStarted else { return }
        let now = uptimeProvider()
        if force || lastWorkspaceSweepAt == nil
            || now - (lastWorkspaceSweepAt ?? now) >= Self.workspaceSweepInterval
        {
            pendingWorkspaceSweepTask?.cancel()
            pendingWorkspaceSweepTask = nil
            reconcileWithWorkspace()
            return
        }

        guard pendingWorkspaceSweepTask == nil, let lastWorkspaceSweepAt else { return }
        let delay = max(0, Self.workspaceSweepInterval - (now - lastWorkspaceSweepAt))
        pendingWorkspaceSweepTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            } catch {
                return
            }
            guard let self, self.isStarted else { return }
            self.pendingWorkspaceSweepTask = nil
            self.reconcileWithWorkspace()
        }
    }

    /// workspace 관측과 POSIX 세대를 대조해 누락·PID 재사용·정책 변경을 조정.
    /// 제품 경로는 간격을 제한한 요청을 사용하며 테스트는 이 진입점으로 직접 검증.
    func reconcileWithWorkspace() {
        guard isStarted else { return }
        lastWorkspaceSweepAt = uptimeProvider()

        let liveApplications = workspaceObservationProvider == nil ? workspace.runningApplications : []
        let observations: [RunningStateSweepDecision.Observation]
        if let workspaceObservationProvider {
            observations = workspaceObservationProvider()
        } else {
            observations = liveApplications.compactMap { application in
                let pid = application.processIdentifier
                guard let bundleID = application.bundleIdentifier, !bundleID.isEmpty,
                    let generation = processGeneration(pid: pid)
                else { return nil }
                return RunningStateSweepDecision.Observation(
                    generation: generation,
                    bundleID: bundleID,
                    isHidden: application.isHidden,
                    activationPolicy: application.activationPolicy == .regular ? .regular : .nonRegular
                )
            }
        }
        let observationsByPID = Dictionary(
            observations.map { ($0.generation.pid, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let trackedByPID = processesByPID.mapValues { state in
            RunningStateSweepDecision.Tracked(
                generation: state.identity.generation,
                bundleID: state.bundleID,
                isHidden: state.isHidden
            )
        }
        // 메인 스레드의 시스템 호출을 줄이도록 관측된 세대는 재사용하고 누락된 추적 PID만 추가 조회.
        var currentGenerations: [pid_t: ProcessGeneration?] = observationsByPID.mapValues { Optional($0.generation) }
        for pid in trackedByPID.keys where !currentGenerations.keys.contains(pid) {
            currentGenerations[pid] = processGeneration(pid: pid)
        }
        let plan = RunningStateSweepDecision.plan(
            trackedByPID: trackedByPID,
            observationsByPID: observationsByPID,
            currentGenerationsByPID: currentGenerations
        )
        let applicationsByPID = Dictionary(
            liveApplications.map { ($0.processIdentifier, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        apply(plan, applicationsByPID: applicationsByPID)
    }

    /// 전체 조정과 단일 프로세스 KVO 조정에 같은 제거·등록·재확인 규칙 적용.
    private func apply(
        _ plan: RunningStateSweepDecision.Plan,
        applicationsByPID: [pid_t: NSRunningApplication]
    ) {
        for removal in plan.removals {
            guard processesByPID[removal.pid]?.identity.generation == removal.generation else { continue }
            processesByPID.removeValue(forKey: removal.pid)
            cancelPolicyRecheck(forPID: removal.pid)
            cancelTerminationRecheck(forPID: removal.pid)
        }
        for observation in plan.regularUpserts {
            let identity = ProcessIdentity(generation: observation.generation, bundleID: observation.bundleID)
            evictStaleProcessState(for: identity)
            cancelPolicyRecheck(forPID: observation.generation.pid)
            processesByPID[observation.generation.pid] = ProcessState(
                identity: identity,
                bundleID: observation.bundleID,
                isHidden: observation.isHidden
            )
            if let application = applicationsByPID[observation.generation.pid] {
                observePolicy(of: application, identity: identity)
            }
        }
        for observation in plan.nonRegularConfirmations {
            guard let application = applicationsByPID[observation.generation.pid] else { continue }
            schedulePolicyRechecks(
                for: application,
                identity: ProcessIdentity(
                    generation: observation.generation,
                    bundleID: observation.bundleID
                ),
                removeTrackedOnNextNonRegularConfirmation: true
            )
        }
        publishProjection()
    }

    /// 같은 세대·번들의 비일반 앱 전환이 재확인된 경우에만 실행 표시 제거.
    func confirmNonRegular(pid: pid_t, generation: ProcessGeneration, bundleID: String) {
        guard let state = processesByPID[pid],
            state.identity.generation == generation,
            state.bundleID == bundleID
        else { return }
        processesByPID.removeValue(forKey: pid)
        logger.info(
            "non-regular confirmed: pid=\(pid) \(bundleID, privacy: .public) dropped from the running projection"
        )
        publishProjection()
    }

    // MARK: - 앱 활성화 정책 변경 감시

    /// 추적 세대별 실행 정책을 한 번 관측하고 변경 알림은 메인 액터로 전달.
    private func observePolicy(of application: NSRunningApplication, identity: ProcessIdentity) {
        let pid = identity.generation.pid
        if policyObservationsByPID[pid]?.identity == identity { return }
        let observation = application.observe(\.activationPolicy) { [weak self] application, _ in
            Task { @MainActor [weak self] in
                self?.handlePolicyChange(application, identity: identity)
            }
        }
        policyObservationsByPID[pid] = PolicyObservation(
            identity: identity,
            application: application,
            observation: observation
        )
    }

    /// 단일 프로세스에도 전체 조정과 같은 판정 적용. 일반 앱 복귀는 즉시 반영.
    /// 비일반 전환은 0.2초 뒤 같은 세대·번들로 재확인하고 읽을 수 없는 관측은 미확정으로 유지.
    private func handlePolicyChange(_ application: NSRunningApplication, identity: ProcessIdentity) {
        let pid = identity.generation.pid
        guard isStarted, let state = processesByPID[pid], state.identity == identity else { return }
        let currentGeneration = processGeneration(pid: pid)
        var observationsByPID: [pid_t: RunningStateSweepDecision.Observation] = [:]
        if let currentGeneration,
            let bundleID = application.bundleIdentifier, !bundleID.isEmpty
        {
            let isRegular = application.activationPolicy == .regular
            observationsByPID[pid] = RunningStateSweepDecision.Observation(
                generation: currentGeneration,
                bundleID: bundleID,
                isHidden: application.isHidden,
                activationPolicy: isRegular ? .regular : .nonRegular
            )
            if !isRegular {
                logger.info(
                    "policy left .regular: pid=\(pid) \(bundleID, privacy: .public), confirming before dropping the running dot"
                )
            }
        }
        let plan = RunningStateSweepDecision.plan(
            trackedByPID: [
                pid: RunningStateSweepDecision.Tracked(
                    generation: state.identity.generation,
                    bundleID: state.bundleID,
                    isHidden: state.isHidden
                )
            ],
            observationsByPID: observationsByPID,
            currentGenerationsByPID: [pid: currentGeneration]
        )
        apply(plan, applicationsByPID: [pid: application])
    }

    /// 토큰이 지정되면 같은 작업만 취소해 새로 예약한 정책 확인 보호.
    private func cancelPolicyRecheck(forPID pid: pid_t, token: UUID? = nil) {
        guard let recheck = policyRechecksByPID[pid],
            token == nil || recheck.token == token
        else { return }
        policyRechecksByPID.removeValue(forKey: pid)
        recheck.task.cancel()
    }

    /// 등록부를 먼저 비운 뒤 모든 정책 확인 작업에 취소 전달.
    private func cancelAllPolicyRechecks() {
        let rechecks = Array(policyRechecksByPID.values)
        policyRechecksByPID.removeAll()
        for recheck in rechecks {
            recheck.task.cancel()
        }
    }

    /// 토큰이 지정되면 같은 작업만 취소해 새 프로세스의 종료 확인 보호.
    private func cancelTerminationRecheck(forPID pid: pid_t, token: UUID? = nil) {
        guard let recheck = terminationRechecksByPID[pid],
            token == nil || recheck.token == token
        else { return }
        terminationRechecksByPID.removeValue(forKey: pid)
        recheck.task.cancel()
    }

    /// 등록부를 먼저 비운 뒤 모든 종료 확인 작업에 취소 전달.
    private func cancelAllTerminationRechecks() {
        let rechecks = Array(terminationRechecksByPID.values)
        terminationRechecksByPID.removeAll()
        for recheck in rechecks {
            recheck.task.cancel()
        }
    }

    /// 번들별 실행 여부와 모든 인스턴스가 숨겨졌는지를 계산해 변경된 집합만 게시.
    private func publishProjection() {
        // 추적에서 제거된 세대의 KVO도 이 지점에서 해제.
        policyObservationsByPID = policyObservationsByPID.filter { pid, observation in
            processesByPID[pid]?.identity == observation.identity
        }
        let grouped = Dictionary(grouping: processesByPID.values, by: \ProcessState.bundleID)
        let nextRunning = Set(grouped.keys)
        let nextHidden = Set(
            grouped.compactMap { bundleID, processes in
                processes.allSatisfy(\.isHidden) ? bundleID : nil
            }
        )

        if runningBundleIDs != nextRunning {
            runningBundleIDs = nextRunning
        }
        if hiddenBundleIDs != nextHidden {
            hiddenBundleIDs = nextHidden
        }
    }

    private nonisolated static func application(from notification: Notification) -> NSRunningApplication? {
        notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    }
}
