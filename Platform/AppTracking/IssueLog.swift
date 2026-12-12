import Darwin
import Foundation
import os

/// 사용자에게 표시할 문제와 진단에만 남길 관측 사건의 구분.
enum IssueKind: String, Codable, CaseIterable {
    case phantomHealed, appUnreadable, fullscreenFlapping, windowLiftStopped
    case tabFoldSplit, seatReleasedEarly, seatCreatedBySweep

    var isIssue: Bool {
        switch self {
        case .phantomHealed, .appUnreadable, .fullscreenFlapping, .windowLiftStopped: return true
        case .tabFoldSplit, .seatReleasedEarly, .seatCreatedBySweep: return false
        }
    }

    var sentence: String {
        switch self {
        case .phantomHealed: return String(localized: "An extra window button appeared")
        case .appUnreadable:
            return String(
                localized: "Window details were temporarily unavailable. Buttons may have been slow to update."
            )
        case .fullscreenFlapping:
            return String(localized: "The taskbar kept appearing and disappearing during a full-screen transition")
        case .windowLiftStopped:
            return String(
                localized: "Window resizing paused because the window couldn’t be kept clear of the taskbar"
            )
        case .tabFoldSplit, .seatReleasedEarly, .seatCreatedBySweep: return rawValue
        }
    }

    /// 자동 복구된 사건이 미해결 오류로 읽히지 않도록 목록에 표시할 처리 상태.
    var statusLabel: String {
        switch self {
        case .phantomHealed: return String(localized: "Fixed automatically")
        case .appUnreadable, .fullscreenFlapping, .windowLiftStopped: return String(localized: "Recorded")
        case .tabFoldSplit, .seatReleasedEarly, .seatCreatedBySweep: return ""
        }
    }
}

/// 창 위치 조정에서 관측한 중단 사유. 되돌린 주체가 앱·타일링 도구·사용자 중 누구인지는 단정하지 않음.
enum IssueLiftStopReason: String, Codable {
    case didNotApply, reverted
}

/// 창 위치 조정이 중단된 순간의 화면 정보. 보고서 복사 전에 화면 연결·배율이 바뀌어도 당시 값 유지.
struct IssueScreen: Equatable {
    let width: Int
    let height: Int
    let scale: Double
    let builtIn: Bool
}

/// 영구 저장하는 세부 정보는 열거형·숫자·불리언으로 제한.
struct IssueDetail: Codable, Equatable {
    var releaseReason: InventorySeatReleasedReason?
    var hasDestroyEvidence: Bool?
    var ageSeconds: Double?
    var consecutiveReads: Int?
    var toggles: Int?
    var liftStopReason: IssueLiftStopReason?
    var screenWidth: Int?
    var screenHeight: Int?
    var screenScale: Double?
    var builtInScreen: Bool?

    /// 창 조정 중단 사유·화면별로 집계를 분리해 다른 화면의 세부 정보가 마지막 값으로 덮이지 않도록 처리.
    var aggregationScope: String {
        guard let liftStopReason else { return "" }
        let screen = screenWidth.map { "\($0)x\(screenHeight ?? 0)@\(screenScale ?? 0)-\(builtInScreen == true)" }
        return liftStopReason.rawValue + "|" + (screen ?? "?")
    }
}

/// 실제 관측 조건이 충족된 경우에만 생성하는 진단 사건.
struct IssueEvent: Equatable {
    let kind: IssueKind
    var detail = IssueDetail()

    /// 익명 집계에 허용한 문제 종류와 창 조정 중단 사유만 반환.
    fileprivate var telemetryDiagnostic: TelemetryDiagnostic? {
        switch kind {
        case .phantomHealed: return .phantomHealed
        case .appUnreadable: return .appUnreadable
        case .fullscreenFlapping: return .fullscreenFlapping
        case .windowLiftStopped:
            switch detail.liftStopReason {
            case .didNotApply: return .windowLiftDidNotApply
            case .reverted: return .windowLiftReverted
            case nil: return nil
            }
        case .tabFoldSplit, .seatReleasedEarly, .seatCreatedBySweep: return nil
        }
    }

    /// 불필요한 슬롯을 실제로 정리했을 때만 자동 복구 사건 생성.
    static func phantomHealed(didHeal: Bool) -> Self? {
        didHeal ? Self(kind: .phantomHealed) : nil
    }

    /// 기존 슬롯이 있는데도 최소화 후보로 새 슬롯을 만들었으면 탭 분리 가능성 기록.
    static func tabFoldSplit(isMinimized: Bool, hasPlacedSeat: Bool, createdNewSeat: Bool) -> Self? {
        isMinimized && hasPlacedSeat && createdNewSeat ? Self(kind: .tabFoldSplit) : nil
    }

    /// 연속 조회 실패가 세 번째에 도달한 순간만 기록해 같은 실패의 반복 알림 방지.
    static func appUnreadable(consecutiveReads: Int) -> Self? {
        consecutiveReads == 3 ? Self(kind: .appUnreadable, detail: IssueDetail(consecutiveReads: 3)) : nil
    }

    /// 한 구간에서 네 번 이상 표시가 바뀌고 아직 보고하지 않았을 때만 사건 생성.
    static func fullscreenFlapping(toggles: Int, alreadyReported: Bool) -> Self? {
        toggles >= 4 && !alreadyReported ? Self(kind: .fullscreenFlapping, detail: IssueDetail(toggles: toggles)) : nil
    }

    /// 프로세스 종료를 제외하고 생성 후 10초 미만에 해제한 슬롯을 관측 사건으로 기록.
    static func seatReleasedEarly(
        _ seat: WindowEntry,
        reason: InventorySeatReleasedReason,
        hasDestroyEvidence: Bool,
        at: Date
    ) -> Self? {
        let age = at.timeIntervalSince(seat.createdAt)
        guard age >= 0, age < 10, reason != .processGone else { return nil }
        return Self(
            kind: .seatReleasedEarly,
            detail: IssueDetail(
                releaseReason: reason,
                hasDestroyEvidence: reason == .leftCGList ? hasDestroyEvidence : nil,
                ageSeconds: age
            )
        )
    }

    /// 위치 조정을 중단한 사유와 당시 화면 정보를 고정된 필드로 기록.
    static func windowLiftStopped(reason: IssueLiftStopReason, screen: IssueScreen?) -> Self {
        Self(
            kind: .windowLiftStopped,
            detail: IssueDetail(
                liftStopReason: reason,
                screenWidth: screen?.width,
                screenHeight: screen?.height,
                screenScale: screen?.scale,
                builtInScreen: screen?.builtIn
            )
        )
    }

    /// 이미 추적하던 앱에서 정기 조정으로 새 슬롯을 발견한 경우만 기록.
    static func seatCreatedBySweep(alreadyTracked: Bool, source: InventoryReconcileSource, isNewSeat: Bool) -> Self? {
        alreadyTracked && source == .periodicReconcile && isNewSeat ? Self(kind: .seatCreatedBySweep) : nil
    }
}

/// 제한 시간이 있는 정기 조회의 연속 실패 횟수. 조회 성공 시 즉시 초기화.
struct IssueUnreadStreak {
    private(set) var count = 0

    /// 이벤트 조회 실패는 횟수를 늘리지 않고 세 번째 정기 실패를 한 번만 보고.
    mutating func read(source: InventoryReconcileSource, timed: Bool, unread: Bool) -> IssueEvent? {
        if !unread {
            count = 0
            return nil
        }
        guard source == .periodicReconcile, timed else { return nil }
        count = min(4, count + 1)
        return IssueEvent.appUnreadable(consecutiveReads: count)
    }
}

/// 최근 10초의 전체 화면 관련 표시 전환을 집계하고 기준 아래로 내려가면 새 구간으로 재설정.
struct IssueFullscreenBurst {
    private var fullscreenHide = false
    private var times: [Date] = []
    private var reported = false

    /// 전체 화면으로 숨김·복귀한 전환만 세어 같은 반복 구간에서는 한 번만 보고.
    mutating func change(visible: Bool, fullscreenReason: Bool, at: Date) -> IssueEvent? {
        times.removeAll { at.timeIntervalSince($0) > 10 || $0 > at }
        let qualifies = visible ? fullscreenHide : fullscreenReason
        fullscreenHide = !visible && fullscreenReason
        if qualifies { times.append(at) }
        if times.count < 4 { reported = false }
        guard qualifies else { return nil }
        let event = IssueEvent.fullscreenFlapping(toggles: times.count, alreadyReported: reported)
        if event != nil { reported = true }
        return event
    }
}

/// 같은 사건을 집계한 JSONL 저장 단위. 최근 시각·횟수·구조화된 세부 정보 보관.
struct IssueLogEntry: Codable, Equatable {
    var ts: Date
    let kind: IssueKind
    let bundleID: String
    var count: Int
    var detail: IssueDetail

    var rawLine: String {
        // 보고서에는 저장 JSON을 그대로 싣고 관측 등급 표시는 보고서에만 접두어로 추가.
        let line = (try? Self.encoder().encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return kind.isIssue ? line : "observation " + line
    }

    static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

/// 저장 사건 중 사용자에게 표시할 문제만 일자별 목록으로 집계.
enum IssueList {
    /// 같은 날짜·종류·앱의 횟수를 합치고 가장 최근 사건의 시각·세부 정보 유지.
    static func rows(_ entries: [IssueLogEntry], calendar: Calendar = .current) -> [IssueLogEntry] {
        struct Key: Hashable {
            let day: Date
            let kind: IssueKind
            let bundleID: String
        }
        var merged: [Key: IssueLogEntry] = [:]
        for entry in entries where entry.kind.isIssue {
            let key = Key(day: calendar.startOfDay(for: entry.ts), kind: entry.kind, bundleID: entry.bundleID)
            if let previous = merged[key] {
                var latest = entry.ts > previous.ts ? entry : previous
                latest.count = previous.count + entry.count
                merged[key] = latest
            } else {
                merged[key] = entry
            }
        }
        return merged.values.sorted {
            if $0.ts != $1.ts { return $0.ts > $1.ts }
            if $0.bundleID != $1.bundleID { return $0.bundleID < $1.bundleID }
            return $0.kind.rawValue < $1.kind.rawValue
        }
    }
}

/// 직렬 큐에서 사건을 10분간 집계하고 최대 14일·256KiB까지 로컬 파일에 보관.
final class IssueLog {
    // 공유 기록기는 사용자 동의 후 활성화하며 단위 테스트는 격리된 기록기만 사용.
    static let shared = IssueLog(
        enabled: false,
        allowsCollection: NSClassFromString("XCTestCase") == nil,
        onDiagnostic: TaskbarDiagnostics.record
    )
    static let retention: TimeInterval = 14 * 24 * 60 * 60
    static let byteLimit = 256 * 1024
    static let aggregationInterval: TimeInterval = 10 * 60

    private struct Key: Hashable {
        let kind: IssueKind
        let bundleID: String
        let scope: String
    }
    private struct Pending {
        let openedAt: Date
        var entry: IssueLogEntry
    }
    private let queue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).issue-log", qos: .utility)
    private let directory: URL
    private var enabled: Bool
    private let allowsCollection: Bool
    private let onDiagnostic: ((TelemetryDiagnostic) -> Void)?
    private let now: () -> Date
    private let schedulesTimer: Bool
    private let aggregationInterval: TimeInterval
    private var pending: [Key: Pending] = [:]
    private var timer: DispatchSourceTimer?
    private var failed = false
    var fileURL: URL { directory.appendingPathComponent("issues.jsonl") }

    /// 활성화된 기록기만 기존 파일을 정리하며 테스트는 경로·시계·타이머를 별도 지정 가능.
    init(
        directory: URL = WindowInventoryLogConfiguration.live().directoryURL,
        enabled: Bool = DebugSwitch.issueLog.isEnabled(),
        now: @escaping () -> Date = Date.init,
        schedulesTimer: Bool = true,
        aggregationInterval: TimeInterval = IssueLog.aggregationInterval,
        allowsCollection: Bool = true,
        onDiagnostic: ((TelemetryDiagnostic) -> Void)? = nil
    ) {
        self.directory = directory
        self.enabled = enabled && allowsCollection
        self.allowsCollection = allowsCollection
        self.onDiagnostic = onDiagnostic
        self.now = now
        self.schedulesTimer = schedulesTimer
        self.aggregationInterval = aggregationInterval
        if self.enabled {
            queue.async { [self] in perform { try trim(at: now()) } }
        }
    }

    deinit { timer?.cancel() }

    /// 기록 요청과 같은 큐에서 동의 변경을 적용하고 철회 시 미저장 사건을 폐기.
    func setEnabled(_ enabled: Bool) {
        queue.sync {
            guard allowsCollection, self.enabled != enabled else { return }
            self.enabled = enabled
            if enabled {
                perform { try trim(at: now()) }
            } else {
                timer?.cancel()
                timer = nil
                pending.removeAll()
            }
        }
    }

    /// 닫힌 집계 구간을 먼저 저장하고 같은 종류·앱·범위의 열린 구간에 사건 합산.
    func record(_ event: IssueEvent?, bundleID: String?, at: Date = Date()) {
        guard let event else { return }
        queue.async { [self] in
            guard enabled else { return }
            if let onDiagnostic, let diagnostic = event.telemetryDiagnostic { onDiagnostic(diagnostic) }
            perform {
                try flushClosed(at: at)
                let key = Key(kind: event.kind, bundleID: bundleID ?? "unknown", scope: event.detail.aggregationScope)
                if var value = pending[key] {
                    value.entry.count += 1
                    value.entry.ts = max(value.entry.ts, at)
                    value.entry.detail = event.detail
                    pending[key] = value
                } else {
                    pending[key] = Pending(
                        openedAt: at,
                        entry: IssueLogEntry(
                            ts: at,
                            kind: event.kind,
                            bundleID: key.bundleID,
                            count: 1,
                            detail: event.detail
                        )
                    )
                }
                armTimer()
            }
        }
    }

    /// 조회만으로 열린 집계 구간을 닫지 않고 저장 기록과 대기 기록을 함께 반환.
    func entries() -> [IssueLogEntry] {
        queue.sync { enabled ? snapshot() : [] }
    }

    /// 문제·관측 등급을 모두 포함한 최근 50건을 보고서 문자열로 반환.
    func reportLines() -> [String] {
        queue.sync { enabled ? snapshot().suffix(50).map(\.rawLine) : [] }
    }

    /// 보존 기간 안의 저장·대기 기록을 시간순으로 합치고 기록기 실패 시 빈 결과 반환.
    private func snapshot() -> [IssueLogEntry] {
        guard !failed else { return [] }
        let cutoff = now().addingTimeInterval(-Self.retention)
        return (readEntries() + pending.values.map(\.entry)).filter { $0.ts >= cutoff }
            .sorted { $0.ts < $1.ts }
    }

    /// 앱 종료 시에만 기한 전의 집계 구간도 강제로 저장하고 타이머 해제.
    func flush() {
        queue.sync {
            perform {
                for value in pending.values.sorted(by: { $0.entry.ts < $1.entry.ts }) { try append(value.entry) }
                pending.removeAll()
                timer?.cancel()
                timer = nil
            }
        }
    }

    /// 지정 시각에 기한이 지난 집계만 동기식으로 저장하는 테스트 진입점.
    func flushClosedWindows(at: Date) {
        queue.sync { perform { try flushClosed(at: at) } }
    }

    /// 시작 시각부터 집계 기간이 지난 구간만 오래된 사건부터 파일에 추가.
    private func flushClosed(at: Date) throws {
        let closed = pending.filter { at.timeIntervalSince($0.value.openedAt) >= aggregationInterval }
        for (key, value) in closed.sorted(by: { $0.value.entry.ts < $1.value.entry.ts }) {
            try append(value.entry)
            pending.removeValue(forKey: key)
        }
    }

    /// 가장 먼저 닫힐 집계 구간에 단일 타이머를 예약하고 실행 뒤 남은 구간으로 재예약.
    private func armTimer() {
        timer?.cancel()
        timer = nil
        guard schedulesTimer, let deadline = pending.values.map({ $0.openedAt }).min() else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(
            deadline: .now() + max(0, deadline.addingTimeInterval(aggregationInterval).timeIntervalSince(now()))
        )
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            self.perform {
                try self.flushClosed(at: self.now())
                self.armTimer()
            }
        }
        self.timer = timer
        timer.resume()
    }

    /// JSONL을 줄별로 해독해 손상된 줄은 제외하고 읽을 수 없는 파일은 빈 목록으로 처리.
    private func readEntries() -> [IssueLogEntry] {
        guard let data = try? Data(contentsOf: fileURL) else { return [] }
        let decoder = IssueLogEntry.decoder()
        return data.split(separator: 0x0A).compactMap { try? decoder.decode(IssueLogEntry.self, from: Data($0)) }
    }

    /// 로그 폴더를 만들고 기존 폴더에도 소유자 전용 접근 권한 적용.
    private func prepareDirectory() throws {
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    }

    /// 심볼릭 링크를 따라가지 않고 소유자 전용 파일에 전체 바이트를 기록.
    private func write(_ data: Data, append: Bool) throws {
        try prepareDirectory()
        let fd = Darwin.open(fileURL.path, O_WRONLY | O_CREAT | O_NOFOLLOW | (append ? O_APPEND : O_TRUNC), 0o600)
        guard fd >= 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        defer { Darwin.close(fd) }
        guard fchmod(fd, 0o600) == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let written = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                // 신호로 중단된 쓰기만 재시도하고 나머지 실패는 기록기 중단 경로로 전달.
                if written < 0 && errno == EINTR { continue }
                guard written > 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno)) }
                offset += written
            }
        }
    }

    /// 사건을 한 JSON 줄로 추가하고 크기 제한을 넘으면 오래된 기록 정리.
    private func append(_ entry: IssueLogEntry) throws {
        var data = try IssueLogEntry.encoder().encode(entry)
        data.append(0x0A)
        try write(data, append: true)
        let size = (try FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        if size > Self.byteLimit { try trim(at: now()) }
    }

    /// 14일 지난 기록을 제거하고 크기 초과 시 최근 기록부터 제한의 80%까지 보존.
    private func trim(at: Date) throws {
        let cutoff = at.addingTimeInterval(-Self.retention)
        let originalSize =
            (try? FileManager.default.attributesOfItem(atPath: fileURL.path)[.size] as? NSNumber)?.intValue ?? 0
        var lines = try readEntries().filter { $0.ts >= cutoff }.sorted { $0.ts < $1.ts }.map { entry -> Data in
            var data = try IssueLogEntry.encoder().encode(entry)
            data.append(0x0A)
            return data
        }
        var bytes = lines.reduce(0) { $0 + $1.count }
        if originalSize > Self.byteLimit {
            let target = Self.byteLimit * 4 / 5
            while bytes > target, !lines.isEmpty { bytes -= lines.removeFirst().count }
        }
        try write(lines.reduce(into: Data()) { $0.append($1) }, append: false)
    }

    /// 첫 파일 작업 실패를 시스템 로그에 남기고 추가 쓰기·타이머를 중단.
    private func perform(_ action: () throws -> Void) {
        guard enabled, !failed else { return }
        do { try action() } catch {
            failed = true
            timer?.cancel()
            timer = nil
            Logger(subsystem: TaskbarIdentity.bundleID, category: "issue-log")
                .error("동작 기록을 저장하지 못해 기록을 중단했습니다: \(String(describing: error), privacy: .public)")
        }
    }
}
