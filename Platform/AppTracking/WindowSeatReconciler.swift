import ApplicationServices
import CoreGraphics
import Foundation

/// 한 번의 AX·CG 관측으로 한 앱의 물리 창과 탭 이력을 조정.
@MainActor
struct WindowSeatReconciler {
    /// 여러 회차에 걸쳐 유지하는 좌석 일련번호와 중복 진단 억제 상태.
    final class History {
        fileprivate var nextSeatSerial = 0
        fileprivate var shadowPoolDiagnosticsByPID: [pid_t: ShadowPoolDiagnosticState] = [:]
        fileprivate var heldLogDeduplicator = InventoryPhantomHeldDeduplicator()

        func clearDiagnostics(pid: pid_t) {
            shadowPoolDiagnosticsByPID.removeValue(forKey: pid)
            heldLogDeduplicator.removeAll(pid: pid)
        }

        func clearDiagnostics() {
            shadowPoolDiagnosticsByPID.removeAll()
            heldLogDeduplicator.removeAll()
        }
    }

    fileprivate struct ShadowPoolDiagnosticState {
        var initialized = false
        var updateWasSkipped = false
        var lastSuccessfulRoundID: UInt64?
    }

    /// 최소화 좌석의 유령 여부를 확인하기 전 필요한 연속 AX 누락 시간.
    /// 이후 가시 이력·CG 존재·AX 조회 성공·AX 형제 좌석 존재 조건도 확인.
    private static let phantomReapGrace: TimeInterval = 10.0

    private let app: AppEntry
    private let cgSnapshot: AppTrackerCGWindowSnapshot
    private let now: Date
    private let source: InventoryReconcileSource
    private let eligible: [AXWindowSnapshot]
    private let eligibleByCgID: [CGWindowID: AXWindowSnapshot]
    private let displayTable: WindowDisplayAttribution.Table
    private let reconcileContext: InventoryReconcileContext?
    private let inventoryLog: WindowInventoryAnomalyLog
    private let issueLog: IssueLog
    private let history: History
    private let createdAtByToken: [String: Date]

    private var pid: pid_t { app.pid }
    private var cgIDs: Set<CGWindowID> { cgSnapshot.allWindowIDs }
    private var onScreenCGIDs: Set<CGWindowID> { cgSnapshot.onScreenWindowIDs }
    private var cgPidIDs: Set<CGWindowID> { cgSnapshot.windowIDsByPID[pid] ?? [] }
    private var shadowPool: Set<CGWindowID> { app.shadowTabCgIDs }

    private var usedEligible: Set<CGWindowID> = []
    private var newOrder: [CGWindowID] = []
    private var newByID: [CGWindowID: WindowEntry] = [:]
    private var healedSeats: [(cgID: CGWindowID, token: String, episodeID: UUID)] = []
    private var releasedSeats: [(seat: WindowEntry, reason: InventorySeatReleasedReason)] = []
    private var tearOutCgIDs: Set<CGWindowID> = []

    init(
        app: AppEntry,
        cgSnapshot: AppTrackerCGWindowSnapshot,
        now: Date,
        source: InventoryReconcileSource,
        eligible: [AXWindowSnapshot],
        eligibleByCgID: [CGWindowID: AXWindowSnapshot],
        displayTable: WindowDisplayAttribution.Table,
        reconcileContext: InventoryReconcileContext?,
        inventoryLog: WindowInventoryAnomalyLog,
        issueLog: IssueLog,
        history: History
    ) {
        self.app = app
        self.cgSnapshot = cgSnapshot
        self.now = now
        self.source = source
        self.eligible = eligible
        self.eligibleByCgID = eligibleByCgID
        self.displayTable = displayTable
        self.reconcileContext = reconcileContext
        self.inventoryLog = inventoryLog
        self.issueLog = issueLog
        self.history = history
        createdAtByToken = Dictionary(
            app.windowsByID.values.map { ($0.token, $0.createdAt) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    mutating func reconcile(
        isTombstoned: (CGWindowID) -> Bool,
        subscribeWindow: (AXUIElement, CGWindowID) -> Void,
        applyAbsentSeatProbe: (inout WindowEntry) -> Bool
    ) -> AppEntry {
        reconcileExistingSeats(
            isTombstoned: isTombstoned,
            subscribeWindow: subscribeWindow,
            applyAbsentSeatProbe: applyAbsentSeatProbe
        )
        placeRemainingWindows(subscribeWindow: subscribeWindow)
        resolveHealedSeats()
        recordReleasedSeats(isTombstoned: isTombstoned)
        var result = app
        result.shadowTabCgIDs = updatedShadowPool()
        result.windowOrder = newOrder
        result.windowsByID = newByID
        return result
    }

    /// 같은 PID와 픽셀 단위 프레임의 키. 같은 물리 창에서 활성 탭이 바뀌었는지 확인.
    private func frameKey(_ bounds: CGRect?) -> String? {
        guard let b = bounds else { return nil }
        return
            "\(pid)|\(Int(b.origin.x.rounded())):\(Int(b.origin.y.rounded())):\(Int(b.size.width.rounded())):\(Int(b.size.height.rounded()))"
    }

    private mutating func place(_ e: WindowEntry) {
        newOrder.append(e.cgWindowID)
        newByID[e.cgWindowID] = e
    }

    // 좌석 이력은 CG 목록에 남은 ID만 계승하여 재사용 ID의 오인 병합 방지.
    // 이전 가시 이력 또는 이번 min=false 관측을 계승하여 실제 창을 유령 좌석과 구분.
    private func makeSeat(
        token: String,
        id: CGWindowID,
        snapshot s: AXWindowSnapshot,
        previous: WindowEntry? = nil
    ) -> WindowEntry {
        let previousHoldUntil = previous?.displayUUIDHoldUntil
        let previousDisplayUUID = previous?.displayUUID
        let previousTitle = previous?.cgWindowID == id ? previous?.title : nil
        // 보이는 좌석만 화면 귀속을 갱신. 최소화·숨김·이동 유지 기한 중에는 이전 화면 유지.
        // .distantFuture는 AX에서 실제 보이는 프레임을 확인해야 해제.
        let visible = !s.isMinimized && !app.isHidden
        let fresh = visible ? WindowDisplayAttribution.displayUUID(for: s.bounds, table: displayTable) : nil
        let sticky = previousHoldUntil == .distantFuture
        let held = !sticky && (previousHoldUntil.map { $0 > now } ?? false)
        let displayUUID: String?
        let holdUntil: Date?
        if sticky {
            displayUUID = fresh ?? previousDisplayUUID
            holdUntil = fresh == nil ? previousHoldUntil : nil
        } else if held {
            displayUUID = previousDisplayUUID
            holdUntil = previousHoldUntil
        } else {
            displayUUID = fresh ?? previousDisplayUUID
            holdUntil = nil
        }
        let formerIDs = (previous?.formerCgIDs ?? []).subtracting([id])
        return WindowEntry(
            cgWindowID: id,
            token: token,
            title: s.titleRead.resolvedTitle(previousTitle: previousTitle),
            bounds: s.bounds,
            isMinimized: s.isMinimized,
            isFocused: s.isFocusedWindow,
            everSeenVisible: previous?.everSeenVisible == true || !s.isMinimized,
            formerCgIDs: cgSnapshot.captureFailed ? formerIDs : formerIDs.intersection(cgIDs),
            displayUUID: displayUUID,
            displayUUIDHoldUntil: holdUntil,
            createdAt: createdAtByToken[token] ?? now
        )
    }

    // 동일 프레임의 기존 좌석이 둘 이상이면 창 겹침으로 간주하여 탭 교체 생략.
    private func seatsAtFrame(_ key: String) -> Int {
        app.windowOrder.filter { frameKey(app.windowsByID[$0]?.bounds) == key }.count
    }

    // TabMergeDecision에 넘길 형제 좌석의 프레임은 이번 AX 관측값 사용.
    private func axPresentSeatsForMerge(excluding candidate: CGWindowID) -> [TabMergeDecision.AXPresentSeat] {
        app.windowOrder.compactMap { id in
            guard id != candidate, let snap = eligibleByCgID[id] else { return nil }
            return TabMergeDecision.AXPresentSeat(
                activeCgID: id,
                bounds: snap.bounds,
                isMinimized: snap.isMinimized
            )
        }
    }

    /// 다른 좌석이 이미 사용 중인 창을 탭 전환이나 분리 후보로 선택하지 않음.
    private func replacement(at key: String) -> (AXWindowSnapshot, CGWindowID)? {
        for candidate in eligible {
            guard let id = candidate.cgWindowID, !usedEligible.contains(id), app.windowsByID[id] == nil,
                frameKey(candidate.bounds) == key
            else { continue }
            return (candidate, id)
        }
        return nil
    }

    /// 같은 물리 창의 대표를 유지하거나 교체하면 이전 누락 구간을 끝내고 구독 갱신.
    private mutating func placeObservedSeat(
        _ seat: WindowEntry,
        snapshot: AXWindowSnapshot,
        id: CGWindowID,
        subscribeWindow: (AXUIElement, CGWindowID) -> Void
    ) {
        if inventoryLog.isEnabled, let episodeID = seat.absenceEpisodeID {
            history.heldLogDeduplicator.clear(pid: pid, seatToken: seat.token, episodeID: episodeID)
        }
        var seat = seat
        InventoryAbsenceEpisode.clear(
            absentSince: &seat.minAbsentSince,
            episodeID: &seat.absenceEpisodeID
        )
        place(makeSeat(token: seat.token, id: id, snapshot: snapshot, previous: seat))
        usedEligible.insert(id)
        subscribeWindow(snapshot.element, id)
    }

    /// Pass A에서 기존 좌석의 정체성을 유지하거나 다른 탭으로 대표를 교체.
    private mutating func reconcileExistingSeats(
        isTombstoned: (CGWindowID) -> Bool,
        subscribeWindow: (AXUIElement, CGWindowID) -> Void,
        applyAbsentSeatProbe: (inout WindowEntry) -> Bool
    ) {
        // 활성 cgID가 AX에 남은 형제 좌석 수. AX에서 빠진 유령 후보 자신은 제외.
        let axPresentSeatCount = app.windowOrder.filter { eligibleByCgID[$0] != nil }.count
        // 탭 병합으로 해제한 좌석의 이력은 소유 좌석이 배치된 뒤 Pass A 끝에서 반영.
        var mergedIntoOwner: [(cgID: CGWindowID, ownerActiveCgID: CGWindowID)] = []
        for cgID in app.windowOrder {
            guard var seat = app.windowsByID[cgID] else { continue }
            let X = seat.cgWindowID
            let seatKey = frameKey(seat.bounds)
            if let snapX = eligibleByCgID[X], !usedEligible.contains(X) {
                // 활성 창 X가 이동하고 기존 프레임에 Y가 나타나면 탭 분리 후보.
                // 사용자가 화면 간 이동 중이면 좌석이 X를 따라가야 하므로 유지 기한 동안 분리하지 않음.
                let moveHeld = seat.displayUUIDHoldUntil.map { $0 == .distantFuture || $0 > now } ?? false
                if let seatKey, frameKey(snapX.bounds) != seatKey, !moveHeld,
                    let (Y, yc) = replacement(at: seatKey)
                {
                    // 기존 프레임의 좌석은 token을 유지하며 Y로 교체. 독립 창으로 분리된 X는 탭 이력에서 제외.
                    placeObservedSeat(seat, snapshot: Y, id: yc, subscribeWindow: subscribeWindow)
                    tearOutCgIDs.insert(X)
                    // 분리된 X는 미사용으로 남겨 Pass B에서 새 좌석 생성.
                } else {
                    // 일반 이동은 같은 활성 창 X의 좌석으로 유지.
                    if case .unread(let error) = snapX.titleRead, let reconcileContext {
                        inventoryLog.record(
                            .titleHeld(
                                InventoryTitleHeldPayload(
                                    context: reconcileContext,
                                    pid: pid,
                                    bundleID: app.bundleIdentifier,
                                    seatToken: seat.token,
                                    activeCgID: X,
                                    errorCode: error.rawValue
                                )
                            )
                        )
                    }
                    placeObservedSeat(seat, snapshot: snapX, id: X, subscribeWindow: subscribeWindow)
                }
            } else {
                // AX에서 빠진 X의 기존 프레임에 새 활성 탭이 나타났는지 확인.
                if let seatKey, seatsAtFrame(seatKey) == 1, let (Y, yc) = replacement(at: seatKey) {
                    // 배경으로 전환한 X는 이력에 추가하되 파괴 알림을 받은 ID는 제외.
                    if !isTombstoned(X) { seat.formerCgIDs.insert(X) }
                    placeObservedSeat(seat, snapshot: Y, id: yc, subscribeWindow: subscribeWindow)
                } else if cgSnapshot.captureFailed && !isTombstoned(X) {
                    // CG 조회 실패는 창이 사라졌다는 근거가 아니므로 기존 좌석과 이력 유지.
                    place(seat)
                } else if cgIDs.contains(X) && !isTombstoned(X) {
                    // AX에서 빠졌지만 CG에 남은 창은 마지막 최소화 상태와 앱 숨김 상태로 유지 경로 결정.
                    seat.formerCgIDs.formIntersection(cgIDs)  // CG에서 빠진 ID는 재사용 오인 방지를 위해 이력에서 제거.
                    if seat.isMinimized || app.isHidden {
                        reconcileHiddenSeat(&seat, axPresentSeatCount: axPresentSeatCount)
                    } else {
                        // 최소화·숨김 없이 AX에서 빠진 창은 먼저 다른 창의 배경 탭으로 병합되었는지 확인.
                        // 화면 비표시와 AX 형제 좌석의 동일 CG 프레임이 모두 필요.
                        let mergeVerdict = TabMergeDecision.verdict(
                            candidateIsOnScreen: onScreenCGIDs.contains(X),
                            candidateCGBounds: cgSnapshot.boundsByWindowID[X],
                            candidateSeatBounds: seat.bounds,
                            axPresentSeats: axPresentSeatsForMerge(excluding: X),
                            frameKey: frameKey
                        )
                        if case .release(let owner) = mergeVerdict {
                            releasedSeats.append((seat, .mergedIntoTabbedWindow))
                            if let owner { mergedIntoOwner.append((cgID: X, ownerActiveCgID: owner)) }
                        } else {
                            seat.isFocused = false
                            // AX 조회 성공만으로 창 목록의 완전성은 보장되지 않으므로 CG에 존재하는 좌석 유지.
                            // 파괴 알림 또는 AbsentSeatReleaseDecision의 죽은 요소 확인만 예외.
                            if applyAbsentSeatProbe(&seat) {
                                releasedSeats.append((seat, .hiddenWithoutDestroy))
                            } else {
                                place(seat)
                            }
                        }
                    }
                } else {
                    // CG 목록에서도 사라진 좌석은 닫힌 창으로 해제.
                    releasedSeats.append((seat, .leftCGList))
                }
            }
        }

        // Pass A의 병합 이력을 먼저 반영하여 같은 회차의 최소화 탭에도 적용.
        for merged in mergedIntoOwner {
            newByID[merged.ownerActiveCgID]?.formerCgIDs.insert(merged.cgID)
        }
    }

    private mutating func reconcileHiddenSeat(_ seat: inout WindowEntry, axPresentSeatCount: Int) {
        let X = seat.cgWindowID
        InventoryAbsenceEpisode.beginIfNeeded(
            absentSince: &seat.minAbsentSince,
            episodeID: &seat.absenceEpisodeID,
            now: now
        )
        let absentFor = now.timeIntervalSince(seat.minAbsentSince ?? now)
        let evaluation = PhantomSeatDecision.evaluate(
            everSeenVisible: seat.everSeenVisible,
            axAbsentFor: absentFor,
            threshold: Self.phantomReapGrace,
            cgStillPresent: true,
            axReadSawWindows: !eligible.isEmpty,
            axPresentSiblingCount: axPresentSeatCount
        )
        // 가시 이력이 없고 AX 누락 유예·정상 조회·형제 좌석 조건을 만족한 유령 좌석만 해제.
        // 실제 최소화·숨김 창은 가시 이력 또는 형제 조건으로 보호.
        if evaluation.shouldRelease, let episodeID = seat.absenceEpisodeID {
            healedSeats.append((X, seat.token, episodeID))
            releasedSeats.append((seat, .phantomHealed))
            if inventoryLog.isEnabled {
                history.heldLogDeduplicator.clear(
                    pid: pid,
                    seatToken: seat.token,
                    episodeID: episodeID
                )
            }
        } else {
            if let reconcileContext,
                absentFor >= Self.phantomReapGrace,
                let episodeID = seat.absenceEpisodeID,
                history.heldLogDeduplicator.shouldRecord(
                    pid: pid,
                    seatToken: seat.token,
                    episodeID: episodeID,
                    reasons: evaluation.holdReasons
                )
            {
                inventoryLog.record(
                    .phantomHeld(
                        InventoryPhantomHeldPayload(
                            context: reconcileContext,
                            pid: pid,
                            bundleID: app.bundleIdentifier,
                            seatToken: seat.token,
                            activeCgID: X,
                            absenceEpisodeID: episodeID,
                            holdReasons: evaluation.holdReasons.map(\.rawValue).sorted(),
                            appHidden: app.isHidden,
                            everSeenVisible: seat.everSeenVisible,
                            absentForMs: Int((absentFor * 1_000).rounded()),
                            thresholdMs: Int((Self.phantomReapGrace * 1_000).rounded()),
                            eligibleWindowCount: eligible.count,
                            axPresentSiblingCount: axPresentSeatCount,
                            bounds: seat.bounds.map(InventoryLogRect.init)
                        )
                    )
                )
            }
            seat.isFocused = false
            seat.absentProbe = nil
            place(seat)  // 실제 최소화·앱 숨김 좌석 유지.
        }
    }

    /// Pass B에서 미등록 창과 분리된 탭에 새 좌석을 배정하거나 기존 좌석에 병합.
    private mutating func placeRemainingWindows(subscribeWindow: (AXUIElement, CGWindowID) -> Void) {
        // 최소화 시 노출되는 배경 탭은 이력·이전 배경 집합·정확한 프레임·화면 밖 동일 크기로 병합 판단.
        // 소유 좌석이 하나일 때만 탭 이력 학습. 최소화되지 않은 동일 프레임 창은 별도 좌석 유지.
        var placedForFold: [TabFoldDecision.PlacedSeat] = newOrder.compactMap { id in
            guard let e = newByID[id] else { return nil }
            return TabFoldDecision.PlacedSeat(
                activeCgID: e.cgWindowID,
                bounds: e.bounds,
                isMinimized: e.isMinimized,
                formerCgIDs: e.formerCgIDs
            )
        }
        for s in eligible {
            guard let c = s.cgWindowID, !usedEligible.contains(c), newByID[c] == nil else { continue }
            let verdict = TabFoldDecision.verdict(
                candidateCgID: c,
                candidateBounds: s.bounds,
                candidateIsMinimized: s.isMinimized,
                candidateIsOnScreen: cgSnapshot.captureFailed ? nil : onScreenCGIDs.contains(c),
                candidateIsKnownShadow: shadowPool.contains(c),
                placedSeats: placedForFold,
                frameKey: frameKey
            )
            switch verdict {
            case .fold(let owner, _):
                usedEligible.insert(c)  // 배경 탭은 기존 좌석에 병합.
                if let owner { newByID[owner]?.formerCgIDs.insert(c) }  // 소유자가 하나인 탭만 이력 학습.
            case .newSeat:
                let hadPlacedSeat = !placedForFold.isEmpty
                if s.isMinimized, !placedForFold.isEmpty {
                    // 기존 좌석이 있는데 최소화 후보의 병합 조건이 모두 실패하면 잠재적 카드 분리 지점 기록.
                    // 초기 최소화 창처럼 기존 좌석이 없는 정상 생성은 기록하지 않음.
                    let cand =
                        s.bounds.map { "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.width))x\(Int($0.height))" }
                        ?? "nil"
                    let placedDesc = placedForFold.map { p in
                        let b =
                            p.bounds.map {
                                "\(Int($0.origin.x)),\(Int($0.origin.y)) \(Int($0.width))x\(Int($0.height))"
                            } ?? "nil"
                        return "(cg=\(p.activeCgID) min=\(p.isMinimized) b=[\(b)] hist=\(p.formerCgIDs.sorted()))"
                    }.joined(separator: " ")
                    print(
                        "[tabfold] 최소화된 창에 별도 좌석 생성 pid=\(pid) cg=\(c) b=[\(cand)] onScreen=\(onScreenCGIDs.contains(c)) shadow=\(shadowPool.contains(c)) pool=\(shadowPool.count) placed=\(placedDesc)"
                    )
                    issueLog.record(
                        IssueEvent.tabFoldSplit(
                            isMinimized: s.isMinimized,
                            hasPlacedSeat: hadPlacedSeat,
                            createdNewSeat: true
                        ),
                        bundleID: app.bundleIdentifier,
                        at: now
                    )
                }
                history.nextSeatSerial += 1
                let entry = makeSeat(token: "tabgrp-\(pid)-s\(history.nextSeatSerial)", id: c, snapshot: s)
                issueLog.record(
                    IssueEvent.seatCreatedBySweep(
                        alreadyTracked: true,
                        source: source,
                        isNewSeat: true
                    ),
                    bundleID: app.bundleIdentifier,
                    at: now
                )
                if let reconcileContext {
                    recordCreatedSeat(entry, snapshot: s, hadPlacedSeat: hadPlacedSeat, context: reconcileContext)
                }
                place(entry)
                subscribeWindow(s.element, c)
                placedForFold.append(
                    TabFoldDecision.PlacedSeat(
                        activeCgID: entry.cgWindowID,
                        bounds: entry.bounds,
                        isMinimized: entry.isMinimized,
                        formerCgIDs: entry.formerCgIDs
                    )
                )
            }
        }
    }

    private func recordCreatedSeat(
        _ entry: WindowEntry,
        snapshot s: AXWindowSnapshot,
        hadPlacedSeat: Bool,
        context reconcileContext: InventoryReconcileContext
    ) {
        let c = entry.cgWindowID
        let isOnScreen = onScreenCGIDs.contains(c)
        let creationReason = InventorySeatCreationReason.classify(
            hasPlacedSeat: hadPlacedSeat,
            isTearOut: tearOutCgIDs.contains(c),
            isMinimized: s.isMinimized,
            isOnScreen: isOnScreen
        )
        let relations: [InventorySeatRelation] = newOrder.compactMap { id in
            guard let existing = newByID[id] else { return nil }
            let exactFrame = frameKey(existing.bounds) != nil && frameKey(existing.bounds) == frameKey(s.bounds)
            let nearbyFrame: Bool
            if let lhs = existing.bounds, let rhs = s.bounds {
                nearbyFrame = WindowFrameMatchPolicy.areClose(lhs, rhs)
            } else {
                nearbyFrame = false
            }
            let sizeMatches: Bool
            if let lhs = existing.bounds, let rhs = s.bounds {
                sizeMatches = abs(lhs.width - rhs.width) < 3 && abs(lhs.height - rhs.height) < 3
            } else {
                sizeMatches = false
            }
            return InventorySeatRelation(
                seatToken: existing.token,
                activeCgID: existing.cgWindowID,
                isMinimized: existing.isMinimized,
                everSeenVisible: existing.everSeenVisible,
                bounds: existing.bounds.map(InventoryLogRect.init),
                formerCgIDs: existing.formerCgIDs.sorted(),
                formerContainsCandidate: existing.formerCgIDs.contains(c),
                normalizedTitleMatches: WindowInventoryDiagnosticRelations.normalizedTitlesMatch(
                    existing.title,
                    s.title
                ),
                exactFrameMatches: exactFrame,
                nearbyFrameMatches: nearbyFrame,
                sizeMatches: sizeMatches
            )
        }
        inventoryLog.record(
            .seatCreated(
                InventorySeatCreatedPayload(
                    context: reconcileContext,
                    pid: pid,
                    bundleID: app.bundleIdentifier,
                    seatToken: entry.token,
                    activeCgID: c,
                    creationReason: creationReason,
                    isMinimized: s.isMinimized,
                    isOnScreen: isOnScreen,
                    isFocused: s.isFocusedWindow,
                    appHidden: app.isHidden,
                    bounds: s.bounds.map(InventoryLogRect.init),
                    candidateKnownShadow: shadowPool.contains(c),
                    eligibleWindowCount: eligible.count,
                    minimizedEligibleCount: eligible.filter(\.isMinimized).count,
                    onScreenEligibleCount: eligible.compactMap(\.cgWindowID).filter {
                        onScreenCGIDs.contains($0)
                    }.count,
                    cgWindowCount: cgPidIDs.count,
                    eligibleCgIDs: eligible.compactMap(\.cgWindowID).sorted(),
                    cgWindowIDs: cgPidIDs.sorted(),
                    shadowPool: shadowPool.sorted(),
                    existingSeats: relations
                )
            )
        )
    }

    private mutating func resolveHealedSeats() {
        // 유령 좌석 해제 후 AX 형제 좌석이 하나일 때만 ID 이력 학습. 여러 후보이면 배경 탭 집합으로 처리.
        if !healedSeats.isEmpty {
            let axPresentPlaced = newOrder.filter { eligibleByCgID[$0] != nil }
            let ownerCandidates = axPresentPlaced.compactMap { cgID -> InventoryPhantomOwner? in
                guard let token = newByID[cgID]?.token else { return nil }
                return InventoryPhantomOwner(seatToken: token, activeCgID: cgID)
            }
            let owner = InventoryPhantomOwnerResolution.uniqueOwner(from: ownerCandidates)
            for healed in healedSeats {
                if let owner {
                    newByID[owner.activeCgID]?.formerCgIDs.insert(healed.cgID)
                }
                if let reconcileContext {
                    inventoryLog.record(
                        .phantomHealed(
                            InventoryPhantomHealedPayload(
                                context: reconcileContext,
                                pid: pid,
                                bundleID: app.bundleIdentifier,
                                releasedSeatToken: healed.token,
                                releasedActiveCgID: healed.cgID,
                                absenceEpisodeID: healed.episodeID,
                                ownerSeatToken: owner?.seatToken,
                                ownerActiveCgID: owner?.activeCgID,
                                ownerCandidateCount: ownerCandidates.count
                            )
                        )
                    )
                }
                let ownerDescription = owner.map { String($0.activeCgID) } ?? "확인 불가"
                print("[tabheal] 유령 좌석 해제 pid=\(pid) cg=\(healed.cgID) 소유자=\(ownerDescription)")
                issueLog.record(IssueEvent.phantomHealed(didHeal: true), bundleID: app.bundleIdentifier, at: now)
            }
        }
    }

    private func recordReleasedSeats(isTombstoned: (CGWindowID) -> Bool) {
        for released in releasedSeats {
            issueLog.record(
                IssueEvent.seatReleasedEarly(
                    released.seat,
                    reason: released.reason,
                    hasDestroyEvidence: isTombstoned(released.seat.cgWindowID),
                    at: now
                ),
                bundleID: app.bundleIdentifier,
                at: now
            )
            let snapshot = InventorySeatReleaseSnapshot(app: app, seats: [released.seat])
            for payload in InventorySeatReleasePlan.payloads(
                for: snapshot,
                reason: released.reason,
                context: reconcileContext
            ) {
                inventoryLog.record(.seatReleased(payload))
            }
        }
    }

    private func updatedShadowPool() -> Set<CGWindowID> {
        // 다음 회차의 배경 탭 집합 갱신. AX가 비고 CG에 창이 남은 불확실한 회차는 이전 집합 유지.
        // CG 이탈·min=false 노출은 제외하고, CG에만 남으면서 좌석 활성 ID가 아닌 창은 추가.
        // 최소화 순간 min=true로 AX에 나타난 탭은 집합에 유지.
        let shouldUpdateShadowPool = !cgSnapshot.captureFailed && (!eligible.isEmpty || cgPidIDs.isEmpty)
        if shouldUpdateShadowPool {
            var pool = app.shadowTabCgIDs
            pool.formIntersection(cgPidIDs)
            for s in eligible { if let c = s.cgWindowID, !s.isMinimized { pool.remove(c) } }
            pool.formUnion(cgPidIDs.subtracting(eligibleByCgID.keys).subtracting(newOrder))

            if let reconcileContext {
                var diagnostic = history.shadowPoolDiagnosticsByPID[pid] ?? ShadowPoolDiagnosticState()
                func recordShadowPool(_ status: InventoryShadowPoolStatus) {
                    inventoryLog.record(
                        .shadowPoolState(
                            InventoryShadowPoolPayload(
                                context: reconcileContext,
                                pid: pid,
                                bundleID: app.bundleIdentifier,
                                status: status,
                                previousSuccessfulRoundID: diagnostic.lastSuccessfulRoundID,
                                before: shadowPool.sorted(),
                                after: pool.sorted(),
                                added: pool.subtracting(shadowPool).sorted(),
                                removed: shadowPool.subtracting(pool).sorted(),
                                eligibleWindowCount: eligible.count,
                                cgWindowCount: cgPidIDs.count
                            )
                        )
                    )
                }
                if !diagnostic.initialized {
                    recordShadowPool(.initialized)
                }
                if diagnostic.updateWasSkipped {
                    recordShadowPool(.resumed)
                } else if diagnostic.initialized, pool != shadowPool {
                    recordShadowPool(.changed)
                }
                diagnostic.initialized = true
                diagnostic.updateWasSkipped = false
                diagnostic.lastSuccessfulRoundID = reconcileContext.roundID
                history.shadowPoolDiagnosticsByPID[pid] = diagnostic
            }
            return pool
        } else if let reconcileContext {
            var diagnostic = history.shadowPoolDiagnosticsByPID[pid] ?? ShadowPoolDiagnosticState()
            if !diagnostic.updateWasSkipped {
                inventoryLog.record(
                    .shadowPoolState(
                        InventoryShadowPoolPayload(
                            context: reconcileContext,
                            pid: pid,
                            bundleID: app.bundleIdentifier,
                            status: .updateSkipped,
                            previousSuccessfulRoundID: diagnostic.lastSuccessfulRoundID,
                            before: shadowPool.sorted(),
                            after: shadowPool.sorted(),
                            added: [],
                            removed: [],
                            eligibleWindowCount: eligible.count,
                            cgWindowCount: cgPidIDs.count
                        )
                    )
                )
            }
            diagnostic.updateWasSkipped = true
            history.shadowPoolDiagnosticsByPID[pid] = diagnostic
        }
        return shadowPool
    }
}

extension InventorySeatReleaseSnapshot {
    /// 현재 메모리의 좌석 순서와 상태를 해제 기록용으로 고정.
    init(
        app: AppEntry,
        seats: [WindowEntry]? = nil
    ) {
        let selected = seats ?? app.windowOrder.compactMap { app.windowsByID[$0] }
        self.init(
            pid: app.pid,
            bundleID: app.bundleIdentifier,
            appHidden: app.isHidden,
            seats: selected.map { entry in
                InventorySeatReleaseSnapshot.Seat(
                    seatToken: entry.token,
                    activeCgID: entry.cgWindowID,
                    isMinimized: entry.isMinimized,
                    isFocused: entry.isFocused,
                    everSeenVisible: entry.everSeenVisible,
                    bounds: entry.bounds
                )
            }
        )
    }
}
