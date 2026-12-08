import CoreGraphics
import Darwin
import Foundation
import os

enum InventoryReconcileSource: String, Codable {
    case seed
    case initialEnumeration
    case windowCreated
    case windowDestroyed
    case focusChanged
    case titleChanged
    case frontmostPoll
    case periodicReconcile
    /// 창 누락 확인 요청을 전달하기 위한 조회.
    case absenceProbe
}

struct InventoryAXReadOutcome: Codable, Equatable {
    enum Kind: String, Codable {
        case success
        case unread
    }

    let kind: Kind
    let rawWindowCount: Int
    let errorCode: Int32?

    static func success(count: Int) -> Self {
        Self(kind: .success, rawWindowCount: count, errorCode: nil)
    }

    static func unread(errorCode: Int32) -> Self {
        Self(kind: .unread, rawWindowCount: 0, errorCode: errorCode)
    }
}

struct InventoryReconcileContext: Codable, Equatable {
    let roundID: UInt64
    let appReconcileOrdinal: UInt64
    let source: InventoryReconcileSource
    let gapMs: Int?
    let usedPreloadedAX: Bool
    let axReadOutcome: InventoryAXReadOutcome
}

enum InventoryReconcileReadMode: String, Codable {
    case timed
    case untimed
}

/// 조회 실패 회차의 별도 기록. 진단 회차 시계를 진행시키는 InventoryReconcileContext는 생성하지 않음.
struct InventoryReconcileUnreadPayload: Codable, Equatable {
    let pid: Int32
    let bundleID: String?
    let source: InventoryReconcileSource
    let readMode: InventoryReconcileReadMode
    let usedPreloadedAX: Bool
    let errorCode: Int32
}

struct InventoryTitleHeldPayload: Codable, Equatable {
    let context: InventoryReconcileContext
    let pid: Int32
    let bundleID: String?
    let seatToken: String
    let activeCgID: CGWindowID
    let errorCode: Int32
}

struct InventoryLogRect: Codable, Equatable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double

    init(_ rect: CGRect) {
        x = Double(rect.origin.x)
        y = Double(rect.origin.y)
        width = Double(rect.width)
        height = Double(rect.height)
    }
}

struct InventorySeatRelation: Codable, Equatable {
    let seatToken: String
    let activeCgID: CGWindowID
    let isMinimized: Bool
    let everSeenVisible: Bool
    let bounds: InventoryLogRect?
    let formerCgIDs: [CGWindowID]
    let formerContainsCandidate: Bool
    let normalizedTitleMatches: Bool
    let exactFrameMatches: Bool
    let nearbyFrameMatches: Bool
    let sizeMatches: Bool
}

enum InventorySeatCreationReason: String, Codable {
    case firstSeat
    case tearOut
    case minimizedFoldMiss
    case offscreenNonMinimized
    case visibleUnclaimed

    /// 첫 좌석·탭 분리·최소화·화면 밖 순으로 좌석 생성 원인 분류.
    static func classify(
        hasPlacedSeat: Bool,
        isTearOut: Bool,
        isMinimized: Bool,
        isOnScreen: Bool
    ) -> Self {
        if !hasPlacedSeat { return .firstSeat }
        if isTearOut { return .tearOut }
        if isMinimized { return .minimizedFoldMiss }
        if !isOnScreen { return .offscreenNonMinimized }
        return .visibleUnclaimed
    }
}

struct InventoryPhantomOwner: Equatable {
    let seatToken: String
    let activeCgID: CGWindowID
}

enum InventoryPhantomOwnerResolution {
    /// 소유 후보가 정확히 하나일 때만 유령 좌석 이력 병합 허용.
    static func uniqueOwner(from candidates: [InventoryPhantomOwner]) -> InventoryPhantomOwner? {
        candidates.count == 1 ? candidates[0] : nil
    }
}

struct InventorySessionStartPayload: Codable, Equatable {
    let version: String?
    let build: String?
    let processID: Int32
    let operatingSystem: String
}

struct InventorySeatCreatedPayload: Codable, Equatable {
    let context: InventoryReconcileContext
    let pid: Int32
    let bundleID: String?
    let seatToken: String
    let activeCgID: CGWindowID
    let creationReason: InventorySeatCreationReason
    let isMinimized: Bool
    let isOnScreen: Bool
    let isFocused: Bool
    let appHidden: Bool
    let bounds: InventoryLogRect?
    let candidateKnownShadow: Bool
    let eligibleWindowCount: Int
    let minimizedEligibleCount: Int
    let onScreenEligibleCount: Int
    let cgWindowCount: Int
    let eligibleCgIDs: [CGWindowID]
    let cgWindowIDs: [CGWindowID]
    let shadowPool: [CGWindowID]
    let existingSeats: [InventorySeatRelation]
}

struct InventoryPhantomHeldPayload: Codable, Equatable {
    let context: InventoryReconcileContext
    let pid: Int32
    let bundleID: String?
    let seatToken: String
    let activeCgID: CGWindowID
    let absenceEpisodeID: UUID
    let holdReasons: [String]
    let appHidden: Bool
    let everSeenVisible: Bool
    let absentForMs: Int
    let thresholdMs: Int
    let eligibleWindowCount: Int
    let axPresentSiblingCount: Int
    let bounds: InventoryLogRect?
}

struct InventoryPhantomHealedPayload: Codable, Equatable {
    let context: InventoryReconcileContext
    let pid: Int32
    let bundleID: String?
    let releasedSeatToken: String
    let releasedActiveCgID: CGWindowID
    let absenceEpisodeID: UUID
    let ownerSeatToken: String?
    let ownerActiveCgID: CGWindowID?
    let ownerCandidateCount: Int
}

/// 좌석 해제 사유. 과거 JSONL 해석에 필요한 기존 값도 유지.
enum InventorySeatReleasedReason: String, Codable {
    case processGone
    case leftCGList
    /// 과거 스키마 호환 값. 현재 구현에서는 AX 누락만으로 닫힘 판단 금지.
    case absentBeyondGrace
    case phantomHealed
    /// 다른 창의 네이티브 탭으로 병합되어 좌석 해제.
    case mergedIntoTabbedWindow
    /// 파괴 알림 없이 숨겨졌음을 두 번 확인한 창의 좌석 해제.
    case hiddenWithoutDestroy
}

/// 누락 확인 결과 한 건. 좌석을 해제하지 않은 경우도 기존 AX 요소의 응답을 기록.
struct InventoryAbsenceProbePayload: Codable, Equatable {
    let context: InventoryReconcileContext?
    let pid: Int32
    let bundleID: String?
    let seatToken: String
    let cgWindowID: CGWindowID
    let instanceID: UInt64
    /// 요소 상태: dead / alive / unknown.
    let element: String
    let elementMinimized: Bool?
    let elementErrorCode: Int32?
    let windowSpaceIDs: [Int]?
    let currentSpaceIDs: [Int]?
    let spaceClass: String
    /// 판정 값: release / markFirst / holdMark / notHidden:<reason>.
    let verdict: String
    let probeCount: Int
    let firstHiddenAgeMs: Int?
}

/// 프로세스 종료 시에는 AX·CG 관측값이 없으므로 창 식별자와 이미 알려진 상태만 기록.
struct InventorySeatReleasedPayload: Codable, Equatable {
    let reason: InventorySeatReleasedReason
    let context: InventoryReconcileContext?
    let pid: Int32
    let bundleID: String?
    let seatToken: String
    let activeCgID: CGWindowID
    let isMinimized: Bool
    let isFocused: Bool
    let appHidden: Bool
    let everSeenVisible: Bool
    let bounds: InventoryLogRect?
}

/// 프로세스 단위와 창 단위 해제에서 공유하는 창 상태 스냅샷.
struct InventorySeatReleaseSnapshot {
    let pid: pid_t
    let bundleID: String?
    let appHidden: Bool
    let seats: [Seat]

    struct Seat {
        let seatToken: String
        let activeCgID: CGWindowID
        let isMinimized: Bool
        let isFocused: Bool
        let everSeenVisible: Bool
        let bounds: CGRect?
    }
}

/// 메모리에 보관된 창 순서를 따라 해제 기록을 구성.
enum InventorySeatReleasePlan {
    /// 새 관측 없이 프로세스 소멸 사유의 좌석 해제 목록 구성.
    static func processGonePayloads(for snapshot: InventorySeatReleaseSnapshot) -> [InventorySeatReleasedPayload] {
        payloads(for: snapshot, reason: .processGone, context: nil)
    }

    /// 저장된 좌석 상태를 지정 해제 사유와 대조 회차에 연결.
    static func payloads(
        for snapshot: InventorySeatReleaseSnapshot,
        reason: InventorySeatReleasedReason,
        context: InventoryReconcileContext?
    ) -> [InventorySeatReleasedPayload] {
        snapshot.seats.map { seat in
            InventorySeatReleasedPayload(
                reason: reason,
                context: context,
                pid: snapshot.pid,
                bundleID: snapshot.bundleID,
                seatToken: seat.seatToken,
                activeCgID: seat.activeCgID,
                isMinimized: seat.isMinimized,
                isFocused: seat.isFocused,
                appHidden: snapshot.appHidden,
                everSeenVisible: seat.everSeenVisible,
                bounds: seat.bounds.map(InventoryLogRect.init)
            )
        }
    }
}

struct InventoryOrderProjectionChangedPayload: Codable, Equatable {
    let previousLiveIDs: [String]
    let currentLiveIDs: [String]
    let drawerBundleIDs: [String]
    let appKeyByChipID: [String: String]
}

/// 화면에서 관측한 작업 순서. 이전 순서는 순서 저장소가 로그 생성 시 결합.
struct InventoryOrderProjectionSample: Equatable {
    let currentLiveIDs: [String]
    let appKeyByChipID: [String: String]

    /// 기존 스키마 v1 로그와 호환되도록 사라진 영역은 빈 배열로 기록.
    func payload(previousLiveIDs: [String]) -> InventoryOrderProjectionChangedPayload {
        InventoryOrderProjectionChangedPayload(
            previousLiveIDs: previousLiveIDs,
            currentLiveIDs: currentLiveIDs,
            drawerBundleIDs: [],
            appKeyByChipID: appKeyByChipID
        )
    }
}

struct InventoryOrderMemoryDroppedPayload: Codable, Equatable {
    let chipID: String
    let appKey: String?
    let previousIndex: Int
    let absentForMs: Int
}

struct InventoryOrderChipPlacedPayload: Codable, Equatable {
    let chipID: String
    let appKey: String?
    let index: Int
    let reason: String
}

enum InventoryAdmissionProbeSource: String, Codable {
    case seed
    case scan
    case launchRetry
}

enum InventoryAdmissionReadMode: String, Codable {
    case timed
    case untimed
}

enum InventoryAdmissionProbeReadResult: String, Codable {
    case success
    case unread
}

enum InventoryAdmissionProbeVerdict: String, Codable {
    case admit
    case admitFinderPersistent
    case skipUnread
    case skipNoEligible
    case skipNotRegular
    case skipTerminated
    case skipAlreadyTracked
    case skipIdentityMismatch
    case skipProcessUnavailable
}

struct InventoryAdmissionProbePayload: Codable, Equatable {
    let source: InventoryAdmissionProbeSource
    let pid: Int32
    let bundleID: String?
    let processStartTimeSec: Int64?
    let processStartTimeUsec: Int32?
    let readMode: InventoryAdmissionReadMode
    let messagingTimeoutMs: Int?
    let maxAttempts: Int
    let readResult: InventoryAdmissionProbeReadResult
    let errorCode: Int32?
    let rawWindowCount: Int?
    let eligibleWindowCount: Int?
    let verdict: InventoryAdmissionProbeVerdict
}

enum InventoryShadowPoolStatus: String, Codable {
    case initialized
    case changed
    case updateSkipped
    case resumed
}

struct InventoryShadowPoolPayload: Codable, Equatable {
    let context: InventoryReconcileContext
    let pid: Int32
    let bundleID: String?
    let status: InventoryShadowPoolStatus
    let previousSuccessfulRoundID: UInt64?
    let before: [CGWindowID]
    let after: [CGWindowID]
    let added: [CGWindowID]
    let removed: [CGWindowID]
    let eligibleWindowCount: Int
    let cgWindowCount: Int
}

/// 창별 AX 알림 구독 진단. pid + cgWindowID + instanceID로 연결.
/// instanceID는 같은 세션에서 재사용하지 않음.
struct InventoryWindowSubscriptionPayload: Codable, Equatable {
    enum Event: String, Codable {
        case attempt
        case destroyNotified
        case leftCG
    }

    let event: Event
    /// 초기·갱신 구독을 실행한 대조 회차. 재시도·알림이면 nil.
    let context: InventoryReconcileContext?
    /// 재시도를 실행한 처리 묶음의 ID.
    let flushID: UInt64?
    let pid: Int32
    let bundleID: String?
    let cgWindowID: CGWindowID
    let instanceID: UInt64?
    let previousInstanceID: UInt64?
    let kind: WindowSubscriptionAttemptKind?
    /// 실제 전송한 알림별 AXError 원시값. 항목이 없으면 미시도.
    let results: [String: Int32]?
    let stop: WindowSubscriptionStop?
    let covered: Bool?
    let durationMs: Double?
    /// 파괴 알림이 현재 구독을 제거했는지 여부. 교체 전 요소의 알림이면 false.
    let removedCurrent: Bool?

    init(
        event: Event,
        context: InventoryReconcileContext?,
        flushID: UInt64?,
        pid: Int32,
        bundleID: String?,
        cgWindowID: CGWindowID,
        instanceID: UInt64?,
        previousInstanceID: UInt64? = nil,
        kind: WindowSubscriptionAttemptKind? = nil,
        results: [String: Int32]? = nil,
        stop: WindowSubscriptionStop? = nil,
        covered: Bool? = nil,
        durationMs: Double? = nil,
        removedCurrent: Bool? = nil
    ) {
        self.event = event
        self.context = context
        self.flushID = flushID
        self.pid = pid
        self.bundleID = bundleID
        self.cgWindowID = cgWindowID
        self.instanceID = instanceID
        self.previousInstanceID = previousInstanceID
        self.kind = kind
        self.results = results
        self.stop = stop
        self.covered = covered
        self.durationMs = durationMs
        self.removedCurrent = removedCurrent
    }
}

struct InventorySubscriptionRetryCandidateEntry: Codable, Equatable {
    let pid: Int32
    let cgWindowID: CGWindowID
}

/// 메인 처리 회차에서 모은 재시도 후보와 실제 실행한 한 건의 기록.
struct InventorySubscriptionRetryFlushPayload: Codable, Equatable {
    let flushID: UInt64
    let candidates: [InventorySubscriptionRetryCandidateEntry]
    let skippedInvalid: Int
    let executedPID: Int32?
    let executedCgWindowID: CGWindowID?
    let durationMs: Double?
}

enum WindowInventoryLogEvent: Encodable {
    case sessionStart(InventorySessionStartPayload)
    case seatCreated(InventorySeatCreatedPayload)
    case phantomHeld(InventoryPhantomHeldPayload)
    case phantomHealed(InventoryPhantomHealedPayload)
    case shadowPoolState(InventoryShadowPoolPayload)
    case seatReleased(InventorySeatReleasedPayload)
    case orderProjectionChanged(InventoryOrderProjectionChangedPayload)
    case orderMemoryDropped(InventoryOrderMemoryDroppedPayload)
    case orderChipPlaced(InventoryOrderChipPlacedPayload)
    case admissionProbe(InventoryAdmissionProbePayload)
    case reconcileUnread(InventoryReconcileUnreadPayload)
    case titleHeld(InventoryTitleHeldPayload)
    case windowSubscription(InventoryWindowSubscriptionPayload)
    case subscriptionRetryFlush(InventorySubscriptionRetryFlushPayload)
    case absenceProbe(InventoryAbsenceProbePayload)

    var name: String {
        switch self {
        case .sessionStart: return "sessionStart"
        case .seatCreated: return "seatCreated"
        case .phantomHeld: return "phantomHeld"
        case .phantomHealed: return "phantomHealed"
        case .shadowPoolState: return "shadowPoolState"
        case .seatReleased: return "seatReleased"
        case .orderProjectionChanged: return "orderProjectionChanged"
        case .orderMemoryDropped: return "orderMemoryDropped"
        case .orderChipPlaced: return "orderChipPlaced"
        case .admissionProbe: return "admissionProbe"
        case .reconcileUnread: return "reconcileUnread"
        case .titleHeld: return "titleHeld"
        case .windowSubscription: return "windowSubscription"
        case .subscriptionRetryFlush: return "subscriptionRetryFlush"
        case .absenceProbe: return "absenceProbe"
        }
    }

    /// 이벤트 종류는 외부 봉투에 두고 본문에는 해당 payload만 직렬화.
    func encode(to encoder: Encoder) throws {
        switch self {
        case .sessionStart(let payload): try payload.encode(to: encoder)
        case .seatCreated(let payload): try payload.encode(to: encoder)
        case .phantomHeld(let payload): try payload.encode(to: encoder)
        case .phantomHealed(let payload): try payload.encode(to: encoder)
        case .shadowPoolState(let payload): try payload.encode(to: encoder)
        case .seatReleased(let payload): try payload.encode(to: encoder)
        case .orderProjectionChanged(let payload): try payload.encode(to: encoder)
        case .orderMemoryDropped(let payload): try payload.encode(to: encoder)
        case .orderChipPlaced(let payload): try payload.encode(to: encoder)
        case .admissionProbe(let payload): try payload.encode(to: encoder)
        case .reconcileUnread(let payload): try payload.encode(to: encoder)
        case .titleHeld(let payload): try payload.encode(to: encoder)
        case .windowSubscription(let payload): try payload.encode(to: encoder)
        case .subscriptionRetryFlush(let payload): try payload.encode(to: encoder)
        case .absenceProbe(let payload): try payload.encode(to: encoder)
        }
    }
}

struct WindowInventoryLogConfiguration {
    static let defaultsKey = "InventoryLog"

    let enabled: Bool
    let directoryURL: URL
    let maxFileSize: Int
    let archiveCount: Int

    /// 환경 변수의 명시적 1·0을 우선하고 그 외에는 사용자 설정 적용.
    static func resolvedEnabled(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard
    ) -> Bool {
        switch DebugSwitch.inventoryLog.value(in: environment) {
        case "1": return true
        case "0": return false
        default: return defaults.bool(forKey: defaultsKey)
        }
    }

    /// 사용자 Library 아래에 로그 경로와 크기·보관 개수 기본값 구성.
    static func live(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        defaults: UserDefaults = .standard,
        fileManager: FileManager = .default
    ) -> Self {
        let library =
            fileManager.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library", isDirectory: true)
        return Self(
            enabled: resolvedEnabled(environment: environment, defaults: defaults),
            directoryURL:
                library
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent(TaskbarIdentity.bundleID, isDirectory: true),
            maxFileSize: 1_048_576,
            archiveCount: 4
        )
    }
}

enum WindowInventoryDiagnosticRelations {
    /// 빈 제목을 제외하고 제로폭 문자·양끝 공백·대소문자 정규화 후 비교.
    static func normalizedTitlesMatch(_ lhs: String?, _ rhs: String?) -> Bool {
        let lhs = normalizedTitle(lhs)
        let rhs = normalizedTitle(rhs)
        return !lhs.isEmpty && lhs == rhs
    }

    /// 진단용 제목 비교에서 제로폭 문자와 양끝 공백 제거.
    private static func normalizedTitle(_ title: String?) -> String {
        let scalars =
            title?.unicodeScalars.filter { scalar in
                scalar.value != 0x200B && scalar.value != 0x200C
                    && scalar.value != 0x200D && scalar.value != 0x2060
                    && scalar.value != 0xFEFF
            } ?? []
        return String(String.UnicodeScalarView(scalars))
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }
}

enum InventoryAbsenceEpisode {
    /// 연속 누락의 시작 시각을 유지하며 구간 ID가 없으면 생성.
    static func beginIfNeeded(
        absentSince: inout Date?,
        episodeID: inout UUID?,
        now: Date,
        makeID: () -> UUID = UUID.init
    ) {
        if absentSince == nil {
            absentSince = now
            episodeID = makeID()
        } else if episodeID == nil {
            episodeID = makeID()
        }
    }

    static func clear(absentSince: inout Date?, episodeID: inout UUID?) {
        absentSince = nil
        episodeID = nil
    }
}

struct InventoryPhantomHeldDeduplicator {
    private struct Key: Hashable {
        let pid: Int32
        let seatToken: String
        let episodeID: UUID
    }

    private var reasonsByEpisode: [Key: Set<PhantomSeatDecision.HoldReason>] = [:]

    /// 같은 PID·좌석·누락 구간에서 유지 사유가 바뀐 경우에만 기록 허용.
    mutating func shouldRecord(
        pid: Int32,
        seatToken: String,
        episodeID: UUID,
        reasons: Set<PhantomSeatDecision.HoldReason>
    ) -> Bool {
        let key = Key(pid: pid, seatToken: seatToken, episodeID: episodeID)
        guard reasonsByEpisode[key] != reasons else { return false }
        reasonsByEpisode[key] = reasons
        return true
    }

    mutating func clear(pid: Int32, seatToken: String, episodeID: UUID) {
        reasonsByEpisode.removeValue(forKey: Key(pid: pid, seatToken: seatToken, episodeID: episodeID))
    }

    mutating func removeAll(pid: Int32) {
        reasonsByEpisode = reasonsByEpisode.filter { $0.key.pid != pid }
    }

    mutating func removeAll() {
        reasonsByEpisode.removeAll()
    }
}

final class WindowInventoryAnomalyLog {
    private struct Envelope: Encodable {
        let schemaVersion: Int
        let sessionID: UUID
        let seq: UInt64
        let timestamp: String
        let event: String
        let payload: WindowInventoryLogEvent
    }

    private static let systemLogger = Logger(
        subsystem: TaskbarIdentity.bundleID,
        category: "window-inventory-log"
    )
    private static let processWriteLock = NSLock()

    let sessionID: UUID
    let configuration: WindowInventoryLogConfiguration

    private let queue: DispatchQueue?
    private let queueKey = DispatchSpecificKey<UInt8>()
    private let fileManager: FileManager
    private let failureReporter: (String) -> Void
    private var sequence: UInt64 = 0
    private var disabledAfterFailure = false
    private var didReportFailure = false

    var isEnabled: Bool { configuration.enabled }
    var currentFileURL: URL { configuration.directoryURL.appendingPathComponent("window-inventory.jsonl") }
    var lockFileURL: URL { configuration.directoryURL.appendingPathComponent("window-inventory.lock") }

    init(
        configuration: WindowInventoryLogConfiguration = .live(),
        fileManager: FileManager = .default,
        sessionID: UUID = UUID(),
        failureReporter: ((String) -> Void)? = nil
    ) {
        self.configuration = configuration
        self.fileManager = fileManager
        self.sessionID = sessionID
        self.failureReporter =
            failureReporter ?? { message in
                Self.systemLogger.error("inventory log disabled after error: \(message, privacy: .public)")
            }
        if configuration.enabled {
            self.queue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).window-inventory-log", qos: .utility)
        } else {
            self.queue = nil
        }
        self.queue?.setSpecific(key: queueKey, value: 1)
    }

    /// 활성화된 로그 큐에서 순번을 부여하고 JSONL 한 줄씩 기록.
    func record(_ event: WindowInventoryLogEvent, at occurredAt: Date = Date()) {
        guard let queue else { return }
        queue.async { [self] in
            guard !disabledAfterFailure else { return }
            do {
                sequence += 1
                let envelope = Envelope(
                    schemaVersion: 1,
                    sessionID: sessionID,
                    seq: sequence,
                    timestamp: Self.timestampString(from: occurredAt),
                    event: event.name,
                    payload: event
                )
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.sortedKeys]
                var data = try encoder.encode(envelope)
                data.append(0x0A)
                try append(data)
            } catch {
                disable(after: error)
            }
        }
    }

    /// 자기 큐 안에서 동기 대기하지 않도록 확인한 뒤 예약 기록 완료 대기.
    func flush() {
        guard let queue else { return }
        if DispatchQueue.getSpecific(key: queueKey) == nil {
            queue.sync {}
        }
    }

    func archiveURL(_ index: Int) -> URL {
        configuration.directoryURL.appendingPathComponent("window-inventory.\(index).jsonl")
    }

    /// 프로세스 내부·외부 잠금 아래 불완전한 끝줄 복구와 파일 회전 후 추가 기록.
    private func append(_ data: Data) throws {
        Self.processWriteLock.lock()
        defer { Self.processWriteLock.unlock() }

        try ensureDirectory()

        let lockFD = Darwin.open(lockFileURL.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        guard lockFD >= 0 else { throw posixError("open lock") }
        defer { Darwin.close(lockFD) }
        guard Darwin.lockf(lockFD, F_LOCK, 0) == 0 else { throw posixError("lock") }
        defer { _ = Darwin.lockf(lockFD, F_ULOCK, 0) }
        guard Darwin.chmod(lockFileURL.path, S_IRUSR | S_IWUSR) == 0 else {
            throw posixError("chmod lock")
        }

        var fileFD = try openCurrentFile()
        var shouldClose = true
        defer { if shouldClose { Darwin.close(fileFD) } }

        let repairedSize = try repairTrailingPartialLine(fileFD: fileFD)
        if repairedSize > 0, repairedSize + off_t(data.count) > off_t(configuration.maxFileSize) {
            Darwin.close(fileFD)
            shouldClose = false
            try rotateFiles()
            fileFD = try openCurrentFile()
            shouldClose = true
        }

        try writeAll(data, to: fileFD)
    }

    /// 로그 디렉터리를 생성하고 현재 사용자만 접근하도록 권한 설정.
    private func ensureDirectory() throws {
        try fileManager.createDirectory(
            at: configuration.directoryURL,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        guard Darwin.chmod(configuration.directoryURL.path, S_IRWXU) == 0 else {
            throw posixError("chmod directory")
        }
    }

    /// 현재 사용자만 읽고 쓸 수 있는 추가 기록용 로그 파일 열기.
    private func openCurrentFile() throws -> Int32 {
        let fd = Darwin.open(currentFileURL.path, O_CREAT | O_RDWR | O_APPEND, S_IRUSR | S_IWUSR)
        guard fd >= 0 else { throw posixError("open log") }
        guard Darwin.chmod(currentFileURL.path, S_IRUSR | S_IWUSR) == 0 else {
            Darwin.close(fd)
            throw posixError("chmod log")
        }
        return fd
    }

    /// 중단된 기록의 마지막 불완전한 줄만 제거하고 기록 위치 복원.
    private func repairTrailingPartialLine(fileFD: Int32) throws -> off_t {
        let end = Darwin.lseek(fileFD, 0, SEEK_END)
        guard end >= 0 else { throw posixError("seek log") }
        guard end > 0 else { return 0 }

        let data = try Data(contentsOf: currentFileURL)
        guard data.last != 0x0A else { return end }
        let length = data.lastIndex(of: 0x0A).map { data.distance(from: data.startIndex, to: $0) + 1 } ?? 0
        guard Darwin.ftruncate(fileFD, off_t(length)) == 0 else { throw posixError("truncate log") }
        guard Darwin.lseek(fileFD, 0, SEEK_END) >= 0 else { throw posixError("seek repaired log") }
        return off_t(length)
    }

    /// 가장 오래된 보관본을 제거하고 기존 로그를 뒤 번호부터 이동.
    private func rotateFiles() throws {
        let oldest = archiveURL(configuration.archiveCount)
        if fileManager.fileExists(atPath: oldest.path) {
            try fileManager.removeItem(at: oldest)
        }
        if configuration.archiveCount > 1 {
            for index in stride(from: configuration.archiveCount - 1, through: 1, by: -1) {
                let source = archiveURL(index)
                guard fileManager.fileExists(atPath: source.path) else { continue }
                try fileManager.moveItem(at: source, to: archiveURL(index + 1))
            }
        }
        if fileManager.fileExists(atPath: currentFileURL.path) {
            try fileManager.moveItem(at: currentFileURL, to: archiveURL(1))
        }
    }

    /// 부분 쓰기를 이어가며 데이터 전체를 기록하거나 오류 전달.
    private func writeAll(_ data: Data, to fileFD: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else { return }
            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(fileFD, baseAddress.advanced(by: written), rawBuffer.count - written)
                guard result > 0 else { throw posixError("write log") }
                written += result
            }
        }
    }

    /// 첫 기록 실패 이후 쓰기를 중단하고 실패 원인을 한 번만 보고.
    private func disable(after error: Error) {
        disabledAfterFailure = true
        guard !didReportFailure else { return }
        didReportFailure = true
        failureReporter(String(describing: error))
    }

    /// 현재 POSIX 오류 번호와 작업명을 보존하는 NSError 구성.
    private func posixError(_ operation: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(errno),
            userInfo: [NSLocalizedDescriptionKey: "\(operation): \(String(cString: strerror(errno)))"]
        )
    }

    /// UTC 시각을 소수 초가 포함된 ISO 8601 문자열로 기록.
    private static func timestampString(from date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}
