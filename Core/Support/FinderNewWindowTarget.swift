import Foundation

/// Finder 재열기 이벤트를 사용할 수 없을 때 새 창을 열 폴더를 Finder의 NewWindowTarget 설정에서 선택.
/// 최근 항목·컴퓨터·iCloud Drive처럼 폴더 URL로 열 수 없는 대상과 알 수 없는 설정은 홈 사용.
enum FinderNewWindowTarget: Equatable {
    case folder(URL)
    case home

    /// 사용자 지정 폴더를 읽지 못하면 홈, 볼륨 경로가 빠지면 루트 디렉터리 사용.
    static func resolve(target: String?, path: String?, home: URL) -> FinderNewWindowTarget {
        switch target {
        case "PfHm": return .home
        case "PfDe": return .folder(home.appendingPathComponent("Desktop", isDirectory: true))
        case "PfDo": return .folder(home.appendingPathComponent("Documents", isDirectory: true))
        case "PfLo": return folderURL(path).map(FinderNewWindowTarget.folder) ?? .home
        case "PfVo": return .folder(folderURL(path) ?? URL(fileURLWithPath: "/", isDirectory: true))
        default: return .home
        }
    }

    /// macOS 버전별 URL 해석 차이를 피하도록 로컬 절대 경로와 file URL을 직접 구분.
    private static func folderURL(_ string: String?) -> URL? {
        guard var rest = string, !rest.isEmpty else { return nil }
        if rest.hasPrefix("file://") {
            rest.removeFirst("file://".count)
            if rest.hasPrefix("localhost/") { rest.removeFirst("localhost".count) }
            // 원격 호스트·깨진 퍼센트 인코딩·널 문자가 있는 경로는 사용하지 않음.
            guard rest.hasPrefix("/"), let decoded = rest.removingPercentEncoding else { return nil }
            rest = decoded
        }
        guard rest.hasPrefix("/"), !rest.contains("\0") else { return nil }
        return URL(fileURLWithPath: rest, isDirectory: true)
    }
}

/// 재열기 전송 결과. 시간 초과된 요청은 나중에 창을 열 수 있어 폴더 열기를 재시도하지 않음.
enum FinderReopenOutcome: Equatable {
    case delivered, timedOut
    case failed(Int)

    /// 전송 오류와 응답 오류 중 시간 초과를 우선하며, 0이거나 누락된 오류는 성공으로 처리.
    static func parse(sendError: Int?, replyError: Int?) -> FinderReopenOutcome {
        let errors = [sendError, replyError].compactMap { $0 }.filter { $0 != 0 }
        if errors.contains(-1712) { return .timedOut }
        if let first = errors.first { return .failed(first) }
        return .delivered
    }
}

enum FinderReopenEventGate {
    /// 이벤트가 전달돼도 새 창이 열렸는지는 알 수 없으므로 동작을 확인한 macOS 27부터 사용.
    static let verifiedMinimumMajorVersion = 27

    static func isEnabled(osMajorVersion: Int, killSwitchOn: Bool) -> Bool {
        killSwitchOn && osMajorVersion >= verifiedMinimumMajorVersion
    }
}

/// 끊어진 네트워크 볼륨의 파일 조회는 한 번에 하나만 실행. 제한 시간을 넘긴 응답은 폐기.
final class BoundedDirectoryProbe {
    enum Answer: Equatable { case directory, notDirectory, unknown }

    private let timeout: TimeInterval
    private let isDirectory: (URL) -> Bool
    private let queue = DispatchQueue(label: "\(TaskbarIdentity.bundleID).directory-probe", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false

    init(timeout: TimeInterval, isDirectory: @escaping (URL) -> Bool = BoundedDirectoryProbe.fileSystemIsDirectory) {
        self.timeout = timeout
        self.isDirectory = isDirectory
    }

    /// 이전 조회가 끝나지 않았거나 제한 시간이 지나면 대기 요청을 쌓지 않고 unknown 반환.
    func check(_ url: URL) -> Answer {
        lock.lock()
        guard !busy else {
            lock.unlock()
            return .unknown
        }
        busy = true
        lock.unlock()

        let result = ResultBox()
        let done = DispatchSemaphore(value: 0)
        queue.async { [self] in
            result.set(isDirectory(url))
            lock.lock()
            busy = false
            lock.unlock()
            done.signal()
        }
        guard done.wait(timeout: .now() + timeout) == .success, let value = result.get() else { return .unknown }
        return value ? .directory : .notDirectory
    }

    /// 심볼릭 링크가 가리키는 디렉터리까지 확인하며 없는 경로는 false.
    static func fileSystemIsDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    private final class ResultBox {
        private let lock = NSLock()
        private var value: Bool?
        func set(_ newValue: Bool) {
            lock.lock()
            value = newValue
            lock.unlock()
        }
        func get() -> Bool? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }
}
