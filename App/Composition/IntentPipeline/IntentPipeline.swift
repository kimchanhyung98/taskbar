import AppKit
import Foundation
import os

/// 사용자 의도를 실행 요청으로 바꾸고 창별 실행 피드백을 스냅샷과 대조.
@MainActor
final class IntentPipeline {
    private(set) var feedbackState = IntentFeedbackState()
    private let logger = Logger(subsystem: TaskbarIdentity.bundleID, category: "intent-pipeline")

    private var pendingToggle: (id: WindowID, task: Task<Void, Never>)?
    private let isAppFrontmost: (pid_t) -> Bool
    private let readWindowFrontmost: @Sendable (WindowRecord) -> Bool

    init(
        isAppFrontmost: @escaping (pid_t) -> Bool = { NSRunningApplication(processIdentifier: $0)?.isActive == true },
        readWindowFrontmost: @escaping @Sendable (WindowRecord) -> Bool = {
            PlatformActionExecutor.isWindowFrontmost($0)
        }
    ) {
        self.isAppFrontmost = isAppFrontmost
        self.readWindowFrontmost = readWindowFrontmost
    }

    func cancelPendingPlan() {
        pendingToggle?.task.cancel()
        pendingToggle = nil
    }

    /// 전면 창만 최소화한다. AX·CG 응답이 늦으면 최신 입력과 같은 창에 대해서만 결과를 사용한다.
    func plan(
        _ intent: UserIntent,
        state: @escaping @MainActor () -> (snapshot: DockSnapshot, optimistic: [String: OptimisticWindowState]),
        perform: @escaping @MainActor (PlatformActionRequest) -> Void
    ) {
        let repeated = pendingToggle?.id == intent.windowID
        cancelPendingPlan()
        let initial = state()
        let plan = LifecycleActionPlanner.plan(
            intent: intent,
            snapshot: initial.snapshot,
            optimisticStates: initial.optimistic
        )
        guard case .verifyFrontmost(let target) = plan, target.cgWindowID != nil, !repeated, isAppFrontmost(target.pid)
        else {
            perform(plan.resolved(isFrontmost: false))
            return
        }

        let task = Task.detached(priority: .userInitiated) { [readWindowFrontmost] in
            guard !Task.isCancelled else { return }
            let uncovered = readWindowFrontmost(target)
            await MainActor.run {
                guard !Task.isCancelled else { return }
                self.pendingToggle = nil
                let latest = state()
                guard let current = latest.snapshot.windows[target.id],
                    current.pid == target.pid, current.cgWindowID == target.cgWindowID,
                    current.status != .closedPending, current.status != .disappeared
                else { return }
                let updated = LifecycleActionPlanner.plan(
                    intent: intent,
                    snapshot: latest.snapshot,
                    optimisticStates: latest.optimistic
                )
                perform(updated.resolved(isFrontmost: uncovered && self.isAppFrontmost(target.pid)))
            }
        }
        pendingToggle = (target.id, task)
    }

    func accept(_ intent: UserIntent) -> Bool {
        feedbackState.accept(windowID: intent.windowID.rawValue, action: intent.action)
    }

    /// 토글 의도도 실제 계획한 동작으로 기록해 후속 스냅샷의 성공 조건과 일치시킴.
    func registerPending(intent: UserIntent, request: PlatformActionRequest) -> IntentFeedbackState.RequestID {
        feedbackState.begin(
            windowID: intent.windowID.rawValue,
            action: feedbackAction(for: request),
            at: Date()
        )
    }

    /// 즉시 실패를 반영하되 스냅샷으로 확인할 동작의 성공은 후속 조정까지 대기.
    func registerExecutionResult(_ requestID: IntentFeedbackState.RequestID, success: Bool) {
        feedbackState.finish(requestID, success: success, at: Date())
    }

    func resetFeedback() {
        feedbackState = IntentFeedbackState()
    }

    /// 창별 실제 상태로 피드백을 갱신하고 처리 중 상태를 벗어난 경우만 기록.
    func reconcile(with snapshot: DockSnapshot) {
        let before = feedbackState.entriesByWindowID
        feedbackState.reconcile(snapshot: snapshot, now: Date())
        for (windowID, entry) in feedbackState.entriesByWindowID {
            if let old = before[windowID], old.phase == .pending, entry.phase != .pending {
                logger.info(
                    "[B-pending-cleared] t=\(CFAbsoluteTimeGetCurrent(), privacy: .public) windowID=\(windowID, privacy: .public) action=\(entry.action.rawValue, privacy: .public) → \(entry.phase.rawValue, privacy: .public)"
                )
            }
        }
    }

    /// 요청 종류를 실제 실행 동작으로 변환해 토글 의도와 결과를 분리.
    private func feedbackAction(for request: PlatformActionRequest) -> UserIntentAction {
        switch request.kind {
        case .activateWindow:
            return .activate
        case .minimizeWindow:
            return .minimize
        case .hideApp:
            return .hide
        case .closeWindow:
            return .close
        case .quitApp:
            return .quit
        case .newWindow:
            return .newWindow
        }
    }
}

/// 反馈计时器该不该转的纯判定。
///
/// 为什么抽出来：`AppRuntime` 自己构造 `AppTracker` / `PermissionService`（都要碰 AX / CG），
/// 单测里起不来，所以这张真值表只能锁在纯类型上。规则很短，但有一条是承重的——
/// **runtime 已停时永远 false**：`AppRuntime.trigger()` 的 detached 执行回调会在 `stop()`
/// 之后才回到主线程写反馈态，没有这一条就会把已经停掉的计时器复活，于是 runtime 停了、
/// 计时器还在每 0.5s 空转。
enum FeedbackTickPolicy {
    /// - Parameters:
    ///   - isRunning: runtime 是否在跑（`AppRuntime` 用 `snapshotSubscription != nil` 喂）。
    ///   - hasFeedbackEntries: `IntentFeedbackState` 还有没有待对账的条目。
    ///   - hasOptimisticStates: 乐观态 overlay 还有没有待兑现 / 待超时回弹的条目。
    static func shouldTick(
        isRunning: Bool,
        hasFeedbackEntries: Bool,
        hasOptimisticStates: Bool
    ) -> Bool {
        guard isRunning else { return false }
        return hasFeedbackEntries || hasOptimisticStates
    }
}

struct IntentFeedbackState {
    private(set) var entriesByWindowID: [String: Entry] = [:]
    private var inFlightByWindowID: [String: RequestID] = [:]

    struct RequestID: Hashable, Sendable {
        let windowID: String
        fileprivate let generation: UUID
    }

    func isExecuting(_ requestID: RequestID) -> Bool {
        inFlightByWindowID[requestID.windowID] == requestID
    }

    /// 닫기·종료는 이전 동작의 확인을 기다린다. 허용한 새 입력은 계획 중에도 이전 실행을 대체한다.
    mutating func accept(windowID: String, action: UserIntentAction) -> Bool {
        if (action == .close || action == .quit) && entriesByWindowID[windowID]?.phase == .pending {
            return false
        }
        inFlightByWindowID.removeValue(forKey: windowID)
        return true
    }

    /// 새 동작이 기존 창의 피드백을 대체하며 처리 중 제한 시간도 새로 시작.
    @discardableResult
    mutating func begin(windowID: String, action: UserIntentAction, at timestamp: Date) -> RequestID {
        let requestID = RequestID(windowID: windowID, generation: UUID())
        inFlightByWindowID[windowID] = requestID
        entriesByWindowID[windowID] = Entry(
            action: action,
            phase: .pending,
            updatedAt: timestamp
        )
        return requestID
    }

    /// 현재 요청의 실패는 즉시 기록하고, 활성화·새 창 이외의 성공은 실제 스냅샷에서 확인.
    mutating func finish(_ requestID: RequestID, success: Bool, at timestamp: Date) {
        guard isExecuting(requestID) else { return }
        inFlightByWindowID.removeValue(forKey: requestID.windowID)
        guard let entry = entriesByWindowID[requestID.windowID] else { return }
        if !success {
            update(windowID: requestID.windowID, phase: .failure, at: timestamp)
        } else if entry.action == .activate || entry.action == .newWindow {
            update(windowID: requestID.windowID, phase: .success, at: timestamp)
        }
    }

    /// 실제 창 상태로 성공을 확인하고 처리 중 4초·종료 상태 1.5초 경계를 적용.
    mutating func reconcile(snapshot: DockSnapshot, now: Date) {
        for (windowID, entry) in entriesByWindowID {
            if entry.phase == .pending,
                now.timeIntervalSince(entry.updatedAt) > entry.phase.retention
            {
                update(windowID: windowID, phase: .failure, at: now)
                continue
            }

            // 닫은 창은 스냅샷에서 완전히 제거된 경우도 성공으로 처리.
            guard
                let typedWindowID = snapshot.orderedWindowIDs.first(where: { $0.rawValue == windowID })
                    ?? snapshot.windows.keys.first(where: { $0.rawValue == windowID })
            else {
                if entry.action == .close {
                    update(windowID: windowID, phase: .success, at: now)
                }
                continue
            }

            guard let record = snapshot.windows[typedWindowID] else { continue }

            switch entry.action {
            case .toggle:
                break
            case .activate:
                if record.status == .active {
                    update(windowID: windowID, phase: .success, at: now)
                }
            case .minimize:
                if record.status == .minimized || record.status == .disappeared {
                    update(windowID: windowID, phase: .success, at: now)
                }
            case .hide:
                if record.status == .hidden || record.status == .disappeared {
                    update(windowID: windowID, phase: .success, at: now)
                }
            case .close:
                if record.status == .closedPending {
                    update(windowID: windowID, phase: .success, at: now)
                }
            case .quit:
                if record.status == .disappeared {
                    update(windowID: windowID, phase: .success, at: now)
                }
            case .newWindow:
                // 별도 ID로 생긴 새 창은 실행기 반환 시 이미 성공 처리.
                break
            }
        }

        entriesByWindowID = entriesByWindowID.filter { _, entry in
            now.timeIntervalSince(entry.updatedAt) <= entry.phase.retention
        }
    }

    /// 단계가 바뀔 때만 시각을 갱신해 같은 성공 결과가 1.5초 만료를 계속 미루는 일 방지.
    /// 최소화 애니메이션 중 즉시 읽기는 실패할 수 있으므로 후속 스냅샷의 실패→성공 정정은 허용.
    private mutating func update(windowID: String, phase: FeedbackPhase, at timestamp: Date) {
        guard var entry = entriesByWindowID[windowID], entry.phase != phase else { return }
        entry.phase = phase
        entry.updatedAt = timestamp
        entriesByWindowID[windowID] = entry
    }

    struct Entry: Hashable {
        let action: UserIntentAction
        var phase: FeedbackPhase
        var updatedAt: Date
    }

    enum FeedbackPhase: String, Hashable {
        case pending
        case success
        case failure

        var retention: TimeInterval {
            switch self {
            case .pending:
                return 4.0
            case .success, .failure:
                return 1.5
            }
        }
    }
}
