import AppKit

@MainActor
protocol WindowPreviewSource: AnyObject {
    var canPresentLiveFrame: Bool { get }
    func image() async -> CGImage?
    func liveFrames() -> AsyncStream<CGImage>
    func close()
}

/// 모든 작업표시줄이 공유하는 미리보기 세션. 캡처 하나와 최신 대기 대상만 유지.
@MainActor
final class WindowPreviewSession {
    struct Request: Equatable {
        let tooltip: WindowTitleTooltipRequest
        let surfaceID: String
        let scale: CGFloat
    }

    /// 라이브 프레임은 validRequest 직후 같은 메인 액터 호출에서 표시한다.
    enum TargetValidation { case required, verified }

    /// 새 창 버튼에 포인터가 들어온 뒤 각 캡처를 시작할 시각(초).
    private enum Stage: TimeInterval {
        case first = 0.4
        case refresh = 0.8
        case live = 1.4
    }

    private let isEnabled: () -> Bool
    private let isPermitted: @MainActor () async -> Bool
    private let isCurrent: (Request) -> Bool
    private let groupTargets: (Request) -> [WindowPreviewTarget]
    private let isMemberCurrent: (WindowPreviewTarget) -> Bool
    private(set) var groupImages: [WindowPreviewTarget: CGImage] = [:]
    private var visibleGroupTargets: [WindowPreviewTarget] = []
    private var attemptedGroupTargets: Set<WindowPreviewTarget> = []
    private var groupSource: (any WindowPreviewSource)?
    private var stillPermissionTask: Task<Void, Never>?
    private let makeSource: (Request) -> (any WindowPreviewSource)?
    private let onPresent: (Request, CGImage?, TargetValidation) -> Void
    private let onDismiss: (String) -> Void
    private let onHoldChanged: (String, Bool) -> Void
    private let now: () -> TimeInterval
    private let sleep: @MainActor (TimeInterval) async throws -> Void

    private var current: Request?
    private var generation: UInt64 = 0
    private var warm = false
    private var enteredAt: TimeInterval = 0
    private var pending: Stage?
    private var source: (any WindowPreviewSource)?
    private var presented = false
    private(set) var pointerInPanel = false
    private var image: CGImage?
    private var heldSurfaceID: String?
    private var stageTask: Task<Void, Never>?
    private var exitTask: Task<Void, Never>?
    private var captureTask: Task<Void, Never>?
    private var firstImageTask: Task<Void, Never>?

    /// 권한 조회는 새 대상 진입에만 사용. 캡처 서비스가 직접 확인하면 기본값으로 중복 조회 방지.
    init(
        isEnabled: @escaping () -> Bool,
        isPermitted: @escaping @MainActor () async -> Bool = { true },
        isCurrent: @escaping (Request) -> Bool,
        groupTargets: @escaping (Request) -> [WindowPreviewTarget] = { _ in [] },
        isMemberCurrent: @escaping (WindowPreviewTarget) -> Bool = { _ in true },
        makeSource: @escaping (Request) -> (any WindowPreviewSource)?,
        onPresent: @escaping (Request, CGImage?, TargetValidation) -> Void,
        onDismiss: @escaping (String) -> Void,
        onHoldChanged: @escaping (String, Bool) -> Void,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping @MainActor (TimeInterval) async throws -> Void = { delay in
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
        }
    ) {
        self.isEnabled = isEnabled
        self.isPermitted = isPermitted
        self.isCurrent = isCurrent
        self.makeSource = makeSource
        self.groupTargets = groupTargets
        self.isMemberCurrent = isMemberCurrent
        self.onPresent = onPresent
        self.onDismiss = onDismiss
        self.onHoldChanged = onHoldChanged
        self.now = now
        self.sleep = sleep
    }

    deinit {
        stageTask?.cancel()
        exitTask?.cancel()
        captureTask?.cancel()
        firstImageTask?.cancel()
        stillPermissionTask?.cancel()
    }

    /// 같은 대상의 제목·좌표 변경은 대기 시간을 유지하고 이미 받은 이미지만 재배치.
    func enter(_ tooltip: WindowTitleTooltipRequest, surfaceID: String, scale: CGFloat, fromGroupPanel: Bool = false) {
        let entryTime = now()
        let request = Request(tooltip: tooltip, surfaceID: surfaceID, scale: scale)
        guard isCurrent(request) else {
            dismiss(surfaceID: surfaceID)
            return
        }
        cancelExit()
        let switchingMember =
            fromGroupPanel && presented && current?.surfaceID == surfaceID
            && current?.tooltip.chipID == tooltip.chipID
        pointerInPanel = switchingMember
        if let previous = current, sameTarget(previous, request) {
            updateMetadata(from: previous, to: request)
            captureIfReady()
            return
        }

        let previous = current
        let wasPresented = presented
        invalidatePending()
        if !switchingMember { groupImages.removeAll() }
        _ = reconcileGroupImages(for: request)
        current = request
        enteredAt = entryTime
        presented = false
        image = nil
        let version = generation
        if switchingMember {
            presented = true
            image = request.tooltip.previewTarget.flatMap { groupImages[$0] }
            onPresent(request, image, .required)
        } else if let previous, wasPresented || previous.surfaceID != surfaceID {
            onDismiss(previous.surfaceID)
        }
        guard generation == version, current == request else { return }
        setHeldSurface(surfaceID)
        guard generation == version, current == request else { return }

        guard tooltip.previewTarget != nil, isEnabled() else {
            presentFallback(request)
            return
        }
        schedule(.first, version: version)
    }

    /// 대표 창이 교체되면 이전 대상을 즉시 폐기.
    func refreshMetadata(_ tooltip: WindowTitleTooltipRequest, surfaceID: String) {
        guard let previous = current, previous.surfaceID == surfaceID,
            previous.tooltip.chipID == tooltip.chipID
        else { return }
        guard previous.tooltip.previewTarget == tooltip.previewTarget else {
            dismiss(surfaceID: surfaceID)
            return
        }
        let request = Request(tooltip: tooltip, surfaceID: surfaceID, scale: previous.scale)
        updateMetadata(from: previous, to: request)
    }

    /// 제목·좌표 변경은 대기를 보존하고 최소화·숨김 전환 시에만 같은 창의 캡처 방식을 변경.
    private func updateMetadata(from previous: Request, to request: Request) {
        guard previous != request else { return }
        current = request
        let hasNewMembers = reconcileGroupImages(for: request)
        let modeChanged = previous.tooltip.isMinimizedOrHidden != request.tooltip.isMinimizedOrHidden
        if presented { onPresent(request, image, .required) }
        guard current == request, (presented && hasNewMembers) || (modeChanged && (presented || source != nil)) else {
            return
        }
        invalidatePending()
        if presented { enteredAt = now() }
        schedule(.first, version: generation)
    }

    private func reconcileGroupImages(for request: Request) -> Bool {
        let targets = groupTargets(request)
        let hasNewMembers = targets.contains { !visibleGroupTargets.contains($0) }
        visibleGroupTargets = targets
        groupImages = groupImages.filter { targets.contains($0.key) }
        return hasNewMembers
    }

    /// 이전 화면이나 카드에서 늦게 도착한 이탈은 현재 세션에 적용하지 않음.
    func exit(chipID: String, surfaceID: String) {
        guard current?.surfaceID == surfaceID, current?.tooltip.chipID == chipID, !pointerInPanel else { return }
        scheduleExit()
    }

    /// 카드에서 패널로 넘어온 포인터는 같은 세션과 작업표시줄 표시 보류 유지.
    func enterPanel(surfaceID: String) {
        guard isActive(surfaceID: surfaceID) else { return }
        pointerInPanel = true
        cancelExit()
        captureIfReady()
    }

    /// 패널까지 벗어난 포인터는 최초 이탈 마감부터 종료 대기.
    func exitPanel(surfaceID: String) {
        guard isActive(surfaceID: surfaceID) else { return }
        pointerInPanel = false
        scheduleExit()
    }

    /// 유닛별 감시·정리에서 현재 세션 소유 여부만 조회.
    func isActive(surfaceID: String) -> Bool { current?.surfaceID == surfaceID }

    /// 썸네일을 배치할 공간이 부족하면 캡처를 끝내고 이미지 없는 카드 표시 시도.
    func fallbackIfCurrent(surfaceID: String, target: WindowPreviewTarget) {
        guard let request = current, request.surfaceID == surfaceID, request.tooltip.previewTarget == target,
            image != nil
        else { return }
        presentFallback(request)
        warm = false
    }

    /// 감시 중에는 대상·기능만 재검증. 화면 기록 권한 조회나 캡처 재시도는 수행하지 않음.
    func revalidate() {
        guard let request = current else { return }
        guard isCurrent(request) else {
            dismiss()
            return
        }
        if !isEnabled(), !presented || warm || image != nil {
            presentFallback(request)
        }
    }

    /// 이미지는 즉시 해제하되 취소를 무시하는 캡처가 끝날 때까지 실행 슬롯 유지.
    func dismiss(surfaceID: String? = nil) {
        if let surfaceID, !isActive(surfaceID: surfaceID) { return }
        let previous = current
        invalidatePending()
        cancelExit()
        current = nil
        groupImages.removeAll()
        visibleGroupTargets.removeAll()
        warm = false
        pending = nil
        presented = false
        pointerInPanel = false
        image = nil
        setHeldSurface(nil)
        if let previous { onDismiss(previous.surfaceID) }
    }

    /// 같은 창이라도 대표 창·소유 프로세스·배율·표시 표면 변경은 새 요청으로 취급.
    private func sameTarget(_ lhs: Request, _ rhs: Request) -> Bool {
        lhs.surfaceID == rhs.surfaceID && lhs.scale == rhs.scale
            && lhs.tooltip.chipID == rhs.tooltip.chipID
            && lhs.tooltip.previewTarget == rhs.tooltip.previewTarget
    }

    /// 이전 세대의 대기·결과를 무효화하되 실행 중인 캡처 슬롯은 유지.
    private func invalidatePending() {
        generation &+= 1
        firstImageTask?.cancel()
        firstImageTask = nil
        stageTask?.cancel()
        stageTask = nil
        pending = nil
        source?.close()
        source = nil
        groupSource?.close()
        groupSource = nil
        stillPermissionTask?.cancel()
        stillPermissionTask = nil
        attemptedGroupTargets.removeAll()
        captureTask?.cancel()
    }

    /// 카드나 패널 재진입 시 예약한 이탈만 취소.
    private func cancelExit() {
        exitTask?.cancel()
        exitTask = nil
    }

    /// 감시 타이머가 이탈을 반복 보고해도 최초 200ms 마감은 연장하지 않음.
    private func scheduleExit() {
        // 첫 표시 대기 중에는 즉시 종료. 연속 미리보기에는 패널로 이동할 시간 허용.
        guard warm else {
            dismiss()
            return
        }
        guard exitTask == nil else { return }
        let sleep = sleep
        exitTask = Task { @MainActor [weak self] in
            do { try await sleep(0.2) } catch { return }
            // 기능 해제로 캡처 세대가 바뀌어도 이미 시작한 이탈 마감은 그대로 유지.
            guard !Task.isCancelled, let self else { return }
            self.exitTask = nil
            self.dismiss()
        }
    }

    /// 카드 진입 시각을 기준으로 권한 확인과 직전 캡처에 걸린 시간을 대기에서 제외.
    private func schedule(_ stage: Stage, version: UInt64) {
        if stage == .first { watchStillPermission(version: version) }
        let deadline = enteredAt + (stage == .first && warm ? 0 : stage.rawValue)
        let now = now
        let sleep = sleep
        let isPermitted = isPermitted
        let hasCaptureTarget = current?.tooltip.previewTarget?.cgWindowID != nil
        stageTask = Task { @MainActor [weak self] in
            guard !Task.isCancelled else { return }
            var permitted = hasCaptureTarget
            if stage == .first {
                if hasCaptureTarget { permitted = await isPermitted() }
                guard !Task.isCancelled, self?.generation == version else { return }
            }
            let remaining = deadline - now()
            if remaining > 0 {
                do { try await sleep(remaining) } catch { return }
            }
            guard !Task.isCancelled, let self, self.generation == version else { return }
            self.stageTask = nil
            if stage == .first, !permitted {
                if let latest = self.validRequest(version) { self.presentFallback(latest) }
                return
            }
            self.pending = stage
            if stage == .first { self.scheduleFirstImageFallback(version: version) }
            self.captureIfReady()
        }
    }

    /// 시스템 호출이 늦어져도 진입 2초 뒤 이미지 없는 카드를 표시하며 실행 중 캡처 슬롯은 유지.
    private func scheduleFirstImageFallback(version: UInt64) {
        let remaining = max(0, enteredAt + 2 - now())
        let sleep = sleep
        firstImageTask = Task { @MainActor [weak self] in
            do { try await sleep(remaining) } catch { return }
            guard !Task.isCancelled, let self, let request = self.validRequest(version), self.image == nil else {
                return
            }
            self.firstImageTask = nil
            self.presented = true
            self.warm = true
            self.onPresent(request, nil, .required)
        }
    }

    /// 이전 요청의 늦은 종료까지 슬롯을 점유해 화면·카드 전환 중에도 한 대상만 캡처.
    private func captureIfReady() {
        guard captureTask == nil, pending != nil, exitTask == nil else { return }
        let version = generation
        let liveDeadline = enteredAt + Stage.live.rawValue
        let now = now
        captureTask = Task { @MainActor [weak self] in
            defer {
                self?.captureTask = nil
                self?.captureIfReady()
            }
            guard self?.exitTask == nil, let latest = self?.validRequest(version), let pending = self?.pending else {
                return
            }
            self?.pending = nil
            let hasPendingGroupImages =
                self?.groupTargets(latest).contains {
                    $0 != latest.tooltip.previewTarget && self?.groupImages[$0] == nil
                        && self?.attemptedGroupTargets.contains($0) == false
                } == true
            // 남은 보조 창은 선택한 창을 한 번 갱신한 뒤 캡처하고 라이브로 전환.
            let stage: Stage =
                pending == .refresh && now() >= liveDeadline && !hasPendingGroupImages ? .live : pending
            if stage == .first { self?.source = self?.makeSource(latest) }
            guard let source = self?.source else {
                self?.presentFallback(latest)
                return
            }
            if stage == .live {
                self?.stillPermissionTask?.cancel()
                self?.stillPermissionTask = nil
                for await frame in source.liveFrames() {
                    // 종료 통지와 함께 도착한 마지막 버퍼도 표시 전에 폐기.
                    guard source.canPresentLiveFrame else { break }
                    guard let request = self?.validRequest(version) else { return }
                    self?.image = frame
                    if let target = request.tooltip.previewTarget { self?.groupImages[target] = frame }
                    self?.onPresent(request, frame, .verified)
                }
                await self?.selectedCaptureFailed(version: version)
            } else {
                let frame = await source.image()
                guard let frame else {
                    await self?.selectedCaptureFailed(version: version)
                    return
                }
                guard let self, let request = self.validRequest(version) else { return }
                self.firstImageTask?.cancel()
                self.firstImageTask = nil
                self.presented = true
                self.warm = true
                self.image = frame
                if let target = request.tooltip.previewTarget { self.groupImages[target] = frame }
                self.onPresent(request, frame, .required)
                guard self.generation == version else { return }
                if request.tooltip.isMinimizedOrHidden {
                    source.close()
                    self.source = nil
                    self.watchStillPermission(version: version)
                    await self.captureGroupImages(version: version)
                    return
                }
                if self.groupTargets(request).count > 1 { self.watchStillPermission(version: version) }
                let nextStage: Stage = stage == .first ? .refresh : .live
                self.schedule(nextStage, version: version)
                await self.captureGroupImages(
                    version: version,
                    before: stage == .first ? self.enteredAt + nextStage.rawValue : nil
                )
            }
        }
    }

    /// 선택한 창의 캡처만 중단됐으면 권한과 대상이 유효한 다른 창은 계속 표시.
    private func selectedCaptureFailed(version: UInt64) async {
        guard let request = validRequest(version) else { return }
        guard groupTargets(request).contains(where: { $0 != request.tooltip.previewTarget }),
            await isPermitted()
        else {
            if let current = validRequest(version) { presentFallback(current) }
            return
        }
        guard let current = validRequest(version) else { return }
        firstImageTask?.cancel()
        firstImageTask = nil
        source?.close()
        source = nil
        presented = true
        warm = true
        image = nil
        groupImages = groupImages.filter { $0.key != current.tooltip.previewTarget && isMemberCurrent($0.key) }
        onPresent(current, nil, .required)
        watchStillPermission(version: version)
        await captureGroupImages(version: version)
    }

    private func captureGroupImages(version: UInt64, before deadline: TimeInterval? = nil) async {
        guard let request = validRequest(version) else { return }
        let targets = groupTargets(request)
        for target in targets
        where target != request.tooltip.previewTarget && groupImages[target] == nil
            && !attemptedGroupTargets.contains(target)
        {
            if let deadline, now() >= deadline { return }
            guard let latest = validRequest(version), isMemberCurrent(target),
                groupTargets(latest).contains(target), let tooltip = latest.tooltip.selecting(target)
            else { continue }
            attemptedGroupTargets.insert(target)
            let memberRequest = Request(tooltip: tooltip, surfaceID: latest.surfaceID, scale: latest.scale)
            guard let capture = makeSource(memberRequest) else { continue }
            groupSource = capture
            let frame = await capture.image()
            capture.close()
            guard generation == version else { return }
            groupSource = nil
            guard let current = validRequest(version) else { return }
            if let frame, isMemberCurrent(target), groupTargets(current).contains(target) {
                groupImages[target] = frame
                onPresent(current, image, .required)
                watchStillPermission(version: version)
            }
        }
    }

    private func watchStillPermission(version: UInt64) {
        guard generation == version, stillPermissionTask == nil, image != nil || !groupImages.isEmpty else { return }
        let sleep = sleep
        stillPermissionTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await sleep(1) } catch { return }
                guard let self, self.validRequest(version) != nil else { return }
                guard self.image != nil || !self.groupImages.isEmpty else {
                    // 보조 창의 이미지가 뒤늦게 도착하면 권한 감시를 다시 시작할 수 있게 함.
                    self.stillPermissionTask = nil
                    return
                }
                let permitted = await self.isPermitted()
                guard let request = self.validRequest(version) else { return }
                if !permitted {
                    self.presentFallback(request)
                    return
                }
            }
        }
    }

    private func validRequest(_ version: UInt64) -> Request? {
        guard !Task.isCancelled, generation == version, let request = current else { return nil }
        guard isCurrent(request) else {
            dismiss()
            return nil
        }
        guard isEnabled() else {
            presentFallback(request)
            return nil
        }
        return request
    }

    /// 실패·비활성 대상은 머무는 동안 한 번만 확정해 권한 조회나 캡처를 반복하지 않음.
    private func presentFallback(_ request: Request) {
        invalidatePending()
        presented = true
        warm = isEnabled() && request.tooltip.previewTarget != nil
        image = nil
        groupImages.removeAll()
        onPresent(request, nil, .required)
    }

    /// 대상이 이동하면 이전 화면의 보류를 풀고 현재 화면만 표시 유지.
    private func setHeldSurface(_ surfaceID: String?) {
        guard heldSurfaceID != surfaceID else { return }
        let previous = heldSurfaceID
        heldSurfaceID = surfaceID
        if let previous { onHoldChanged(previous, false) }
        if let surfaceID, heldSurfaceID == surfaceID { onHoldChanged(surfaceID, true) }
    }
}
