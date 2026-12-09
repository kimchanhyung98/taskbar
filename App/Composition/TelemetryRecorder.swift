import Combine
import Foundation

/// 동의한 기간의 중요 사건만 집계. 즉시 전송·보존·재시도에 상한을 두고 철회 시 미전송 데이터 폐기.
@MainActor
final class TelemetryRecorder: ObservableObject {
    static let immediateDailyLimit = 10
    static let pendingLimit = 64
    static let retention: TimeInterval = 7 * 24 * 60 * 60
    static let maximumAttempts = 3

    @Published private(set) var isEnabled: Bool
    var isAvailable: Bool { transport.isConfigured }

    private let defaults: UserDefaults
    private let transport: TelemetryTransport
    private let snapshot: () -> TelemetrySettingsSnapshot
    private let setLocalLogging: (Bool) -> Void
    private let now: () -> Date
    private let appVersion: String
    private let osMajorVersion: Int
    private let buildChannel: String
    private let schedulesHeartbeat: Bool
    private var state: State?
    private var started = false
    private var generation: UInt64 = 0
    private var observer: UUID?
    private var heartbeat: Task<Void, Never>?
    private var inFlight: UUID?

    private enum Key {
        static let enabled = "diagnosticSharingEnabled"
        static let installID = "installID"
        static let state = "pendingDiagnostics.v1"
    }

    private struct Bucket: Codable {
        let day: String
        let appVersion: String
        let osMajorVersion: Int
        let buildChannel: String
        var lastEventAt: Date
        var counts: [TelemetryDiagnostic: Int] = [:]
    }

    private struct Pending: Codable {
        let event: TelemetryEvent
        let requestID: UUID
        let createdAt: Date
        var attempts = 0
        var retryAt: Date?
    }

    private struct State: Codable {
        var schema = 1
        let consentID: UUID
        var activeDay: String?
        var immediateDay: String?
        var immediateCount = 0
        var reported: Set<TelemetryDiagnostic> = []
        var bucket: Bucket?
        var pending: [Pending] = []
    }

    /// 동의 저장소는 일반 설정 초기화와 분리. 초기화만으로 파일·식별자·네트워크 수집을 시작하지 않음.
    init(
        defaults: UserDefaults = UserDefaults(suiteName: TaskbarIdentity.bundleID + ".telemetry")!,
        transport: TelemetryTransport,
        snapshot: @escaping () -> TelemetrySettingsSnapshot,
        setLocalLogging: @escaping (Bool) -> Void = { _ in },
        now: @escaping () -> Date = Date.init,
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "unknown",
        osMajorVersion: Int = ProcessInfo.processInfo.operatingSystemVersion.majorVersion,
        buildChannel: String = {
            #if DEBUG
            return "development"
            #else
            return TelemetryRecorder.releaseBuildChannel(from: Bundle.main.infoDictionary ?? [:])
            #endif
        }(),
        schedulesHeartbeat: Bool = true
    ) {
        self.defaults = defaults
        self.transport = transport
        self.snapshot = snapshot
        self.setLocalLogging = setLocalLogging
        self.now = now
        self.appVersion = appVersion
        self.osMajorVersion = osMajorVersion
        self.buildChannel = buildChannel
        self.schedulesHeartbeat = schedulesHeartbeat
        isEnabled = defaults.object(forKey: Key.enabled) as? Bool == true
        if isEnabled, let data = defaults.data(forKey: Key.state), data.count <= 256 * 1024,
            let saved = try? JSONDecoder().decode(State.self, from: data), saved.schema == 1
        {
            state = saved
        } else {
            defaults.removeObject(forKey: Key.state)
        }
    }

    deinit {
        heartbeat?.cancel()
        if let observer { TaskbarDiagnostics.removeObserver(observer) }
    }

    nonisolated static func releaseBuildChannel(from info: [String: Any]) -> String {
        if let channel = info["TaskbarReleaseChannel"] as? String, channel == "beta" || channel == "stable" {
            return channel
        }
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        return version.contains("beta") ? "beta" : "stable"
    }

    /// 앱 수명 시작 시 저장된 명시적 동의만 반영. 최초 실행은 자동 기록과 통신 모두 비활성.
    func start() {
        guard !started else { return }
        started = true
        if isEnabled {
            activateConsent()
        } else {
            transport.setEnabled(false)
            setLocalLogging(false)
        }
    }

    /// 앱 종료는 동의 철회와 구분. 대기 중인 제한된 요약만 보관하고 새 전송은 시작하지 않음.
    func stop() {
        guard started else { return }
        started = false
        disconnect()
        persist()
    }

    /// 공유 해제 시 구독·진행 요청을 먼저 중단한 뒤 집계와 큐를 삭제해 재동의 시 역전송 방지.
    func setEnabled(_ enabled: Bool) {
        guard enabled != isEnabled, !enabled || isAvailable else { return }
        isEnabled = enabled
        defaults.set(enabled, forKey: Key.enabled)
        if enabled {
            state = State(consentID: UUID())
            if started { activateConsent() }
        } else {
            disconnect()
            state = nil
            defaults.removeObject(forKey: Key.state)
        }
    }

    /// 반복 사건은 횟수로만 누적. 같은 종류의 즉시 보고는 하루 한 번, 전체 하루 10건으로 제한.
    func record(_ diagnostic: TelemetryDiagnostic) {
        guard started, isEnabled, isAvailable else { return }
        let date = now()
        prepareDay(at: date)
        guard var current = state else { return }
        if current.bucket == nil {
            current.bucket = Bucket(
                day: Self.dayString(date),
                appVersion: appVersion,
                osMajorVersion: osMajorVersion,
                buildChannel: buildChannel,
                lastEventAt: date
            )
        }
        if var bucket = current.bucket {
            // 저장값이 손상되어도 덧셈 전에 범위를 제한해 정수 넘침 방지.
            bucket.counts[diagnostic] = min(999_999, max(0, bucket.counts[diagnostic] ?? 0)) + 1
            bucket.lastEventAt = date
            current.bucket = bucket
        }
        if !current.reported.contains(diagnostic), current.immediateCount < Self.immediateDailyLimit {
            current.reported.insert(diagnostic)
            current.immediateCount += 1
            current.pending.append(
                Pending(
                    event: makeEvent(kind: .diagnostic, at: date, diagnostic: diagnostic),
                    requestID: UUID(),
                    createdAt: date
                )
            )
        }
        state = current
        trim(at: date)
        persist()
        drain()
    }

    /// 장시간 실행 중 날짜 변경을 처리하고 재시도 가능한 대기 요청만 전송.
    func tick() {
        guard started, isEnabled, isAvailable else { return }
        prepareDay(at: now())
        persist()
        drain()
    }

    private func activateConsent() {
        generation &+= 1
        if state == nil { state = State(consentID: UUID()) }
        transport.setEnabled(isAvailable)
        observer = TaskbarDiagnostics.observe { [weak self] event, token in
            // 종료 콜백의 마지막 오류도 프로세스 종료 전에 집계 저장. 백그라운드 발생만 메인으로 전달.
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard TaskbarDiagnostics.isCurrent(token) else { return }
                    self?.record(event)
                }
            } else {
                Task { @MainActor [weak self] in
                    guard TaskbarDiagnostics.isCurrent(token) else { return }
                    self?.record(event)
                }
            }
        }
        setLocalLogging(true)
        tick()
        guard schedulesHeartbeat, isAvailable else { return }
        heartbeat = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 60_000_000_000) } catch { return }
                guard !Task.isCancelled else { return }
                self?.tick()
            }
        }
    }

    /// 동의 토큰을 먼저 폐기해 이미 메인 큐에 대기한 사건·응답도 수집 상태를 되살리지 못하게 함.
    private func disconnect() {
        generation &+= 1
        if let observer { TaskbarDiagnostics.removeObserver(observer) }
        observer = nil
        heartbeat?.cancel()
        heartbeat = nil
        transport.setEnabled(false)
        inFlight = nil
        setLocalLogging(false)
    }

    /// 일일 집계는 당시 버전·날짜로 유지하고 활성 요약에는 허용된 현재 설정만 한 번 포함.
    private func prepareDay(at date: Date) {
        if state == nil { state = State(consentID: UUID()) }
        guard var current = state else { return }
        let day = Self.dayString(date)
        if let bucket = current.bucket,
            bucket.day != day || bucket.appVersion != appVersion || bucket.buildChannel != buildChannel
                || bucket.osMajorVersion != osMajorVersion
        {
            if date.timeIntervalSince(bucket.lastEventAt) <= Self.retention {
                for diagnostic in TelemetryDiagnostic.allCases {
                    guard let count = bucket.counts[diagnostic], count > 0 else { continue }
                    let event = TelemetryEvent(
                        id: UUID(),
                        timestamp: bucket.lastEventAt,
                        distinctID: distinctID,
                        kind: .diagnosticDaily,
                        appVersion: bucket.appVersion,
                        osMajorVersion: bucket.osMajorVersion,
                        buildChannel: bucket.buildChannel,
                        day: bucket.day,
                        diagnostic: diagnostic,
                        count: min(count, 1_000_000),
                        settings: nil
                    )
                    current.pending.append(Pending(event: event, requestID: UUID(), createdAt: date))
                }
            }
            current.bucket = nil
        }
        if current.immediateDay != day {
            current.immediateDay = day
            current.immediateCount = 0
            current.reported = []
        }
        current.immediateCount = min(Self.immediateDailyLimit, max(0, current.immediateCount))
        if current.activeDay != day {
            current.activeDay = day
            current.pending.append(
                Pending(
                    event: makeEvent(kind: .dailyActive, at: date, settings: snapshot()),
                    requestID: UUID(),
                    createdAt: date
                )
            )
        }
        state = current
        trim(at: date)
    }

    private var distinctID: String {
        if let value = defaults.string(forKey: Key.installID), let id = UUID(uuidString: value) {
            return "taskbar:" + id.uuidString
        }
        let id = UUID()
        defaults.set(id.uuidString, forKey: Key.installID)
        return "taskbar:" + id.uuidString
    }

    private func makeEvent(
        kind: TelemetryEvent.Kind,
        at date: Date,
        diagnostic: TelemetryDiagnostic? = nil,
        settings: TelemetrySettingsSnapshot? = nil
    ) -> TelemetryEvent {
        TelemetryEvent(
            id: UUID(),
            timestamp: date,
            distinctID: distinctID,
            kind: kind,
            appVersion: appVersion,
            osMajorVersion: osMajorVersion,
            buildChannel: buildChannel,
            day: Self.dayString(date),
            diagnostic: diagnostic,
            count: 1,
            settings: settings
        )
    }

    /// 이벤트당 최대 세 번 시도. 재시도 중에도 UUID·요청 ID·발생 시각은 유지.
    private func drain() {
        guard started, isEnabled, isAvailable, inFlight == nil else { return }
        let date = now()
        trim(at: date)
        guard var current = state,
            let index = current.pending.firstIndex(where: { $0.retryAt.map { $0 <= date } ?? true })
        else { return }
        current.pending[index].attempts += 1
        let pending = current.pending[index]
        state = current
        persist()
        let expectedGeneration = generation
        inFlight = pending.event.id
        transport.send(
            [pending.event],
            requestID: pending.requestID,
            attempt: pending.attempts,
            createdAt: pending.createdAt
        ) { [weak self] result in
            guard let self, self.started, self.isEnabled, self.generation == expectedGeneration,
                self.inFlight == pending.event.id
            else { return }
            self.inFlight = nil
            self.complete(pending, delivery: result)
            self.persist()
            self.drain()
        }
    }

    private func complete(_ pending: Pending, delivery: TelemetryDelivery) {
        guard let index = state?.pending.firstIndex(where: { $0.event.id == pending.event.id }) else { return }
        let retryAfter: TimeInterval?
        switch delivery {
        case let .completed(accepted, retry, after):
            retryAfter = !accepted.contains(pending.event.id) && retry.contains(pending.event.id) ? after ?? 0 : nil
        case let .retry(after):
            retryAfter = after ?? 0
        case .rejected:
            retryAfter = nil
        }
        if let retryAfter, pending.attempts < Self.maximumAttempts {
            let delay = max(pending.attempts == 1 ? 60 : 300, retryAfter)
            state?.pending[index].retryAt = now().addingTimeInterval(delay)
        } else {
            state?.pending.remove(at: index)
        }
    }

    /// 장기 오프라인이나 손상된 저장 데이터가 무제한 전송으로 이어지지 않도록 보존량 제한.
    private func trim(at date: Date) {
        guard var current = state else { return }
        current.pending.removeAll {
            !$0.event.isValid || $0.attempts < 0
                || $0.attempts >= Self.maximumAttempts && $0.event.id != inFlight
                || date.timeIntervalSince($0.event.timestamp) > Self.retention
                || $0.event.timestamp.timeIntervalSince(date) > 24 * 60 * 60
        }
        if current.pending.count > Self.pendingLimit {
            let protected = current.pending.filter { $0.event.id == inFlight }
            let remainder = current.pending.filter { $0.event.id != inFlight }
            current.pending = protected + remainder.suffix(Self.pendingLimit - protected.count)
        }
        state = current
    }

    private func persist() {
        guard isEnabled, let state, let data = try? JSONEncoder().encode(state) else { return }
        defaults.set(data, forKey: Key.state)
    }

    private static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}
