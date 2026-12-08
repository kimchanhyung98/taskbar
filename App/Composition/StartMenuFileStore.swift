import AppKit
import Combine

struct StartMenuFile: Identifiable, Equatable, Sendable {
    let url: URL
    let date: Date
    var id: String { url.absoluteString }
    var name: String { url.lastPathComponent }
}

@MainActor
protocol StartMenuFileQuerying: AnyObject {
    func start(downloads: Bool, limit: Int, completion: @escaping ([StartMenuFile]) -> Void) -> Bool
    func stop()
}

/// 메뉴를 연 동안 최근 파일 → 다운로드 → 최근 앱 순으로 표시할 파일 조회.
@MainActor
final class StartMenuFileStore: ObservableObject {
    struct State: Equatable {
        var files: [StartMenuFile] = []
        var source: StartMenuRecentSource = .files
        var isLoading = false
    }

    @Published private(set) var state = State()
    var files: [StartMenuFile] { state.files }
    var isLoading: Bool { state.isLoading }
    private let metadata: any StartMenuFileQuerying
    private let downloadsURL: URL
    private let readDownloads: @Sendable (URL, Int) -> [StartMenuFile]
    private var downloadTask: Task<Void, Never>?
    private var generation: UInt64 = 0
    private var activeQuery: StartMenuRecentSource?

    init(
        metadata: (any StartMenuFileQuerying)? = nil,
        downloadsURL: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads"),
        readDownloads: @escaping @Sendable (URL, Int) -> [StartMenuFile] = { scanDownloads($0, limit: $1) }
    ) {
        self.metadata = metadata ?? StartMenuMetadataQuery()
        self.downloadsURL = downloadsURL
        self.readDownloads = readDownloads
    }

    func load(source: StartMenuRecentSource, limit: Int) {
        stop()
        guard source != .apps, limit > 0 else { return }
        state = State(source: source == .downloads ? .downloads : .files, isLoading: true)
        startQuery(source: state.source, limit: min(limit, 10), generation: generation)
    }

    private func startQuery(source: StartMenuRecentSource, limit: Int, generation: UInt64) {
        activeQuery = source
        let started = metadata.start(downloads: source == .downloads, limit: limit) { [weak self] results in
            self?.finishQuery(results, source: source, limit: limit, generation: generation)
        }
        if !started { finishQuery([], source: source, limit: limit, generation: generation) }
    }

    /// 빈 결과·시작 실패·시간 초과는 같은 대체 순서 사용. 이전 단계의 늦은 결과는 폐기.
    private func finishQuery(_ results: [StartMenuFile], source: StartMenuRecentSource, limit: Int, generation: UInt64)
    {
        guard self.generation == generation, activeQuery == source else { return }
        activeQuery = nil
        metadata.stop()
        if !results.isEmpty {
            state = State(files: Array(results.prefix(limit)), source: source)
        } else if source == .files {
            startQuery(source: .downloads, limit: limit, generation: generation)
        } else {
            let read = readDownloads
            let directory = downloadsURL
            let worker = Task.detached(priority: .utility) { read(directory, limit) }
            downloadTask = Task { [weak self] in
                let results = await withTaskCancellationHandler {
                    await worker.value
                } onCancel: {
                    worker.cancel()
                }
                guard !Task.isCancelled, let self, self.generation == generation else { return }
                self.state = State(files: Array(results.prefix(limit)), source: .downloads)
                self.downloadTask = nil
            }
        }
    }

    func stop() {
        generation &+= 1
        activeQuery = nil
        metadata.stop()
        downloadTask?.cancel()
        downloadTask = nil
        state = State()
    }

    deinit { downloadTask?.cancel() }

    /// 인덱스가 없어도 폴더 추가 시각으로 조회. 하위 폴더·내용은 읽지 않고 최대 200개·250ms만 탐색.
    nonisolated static func scanDownloads(_ directory: URL, limit: Int) -> [StartMenuFile] {
        guard limit > 0 else { return [] }
        let keys: [URLResourceKey] = [.isRegularFileKey, .isPackageKey, .isSymbolicLinkKey, .addedToDirectoryDateKey]
        let manager = FileManager.default
        guard
            let entries = manager.enumerator(
                at: directory,
                includingPropertiesForKeys: keys,
                options: [.skipsHiddenFiles, .skipsSubdirectoryDescendants, .skipsPackageDescendants],
                errorHandler: { _, _ in false }
            )
        else { return [] }
        let deadline = ProcessInfo.processInfo.systemUptime + 0.25
        let cutoff = Date().addingTimeInterval(-30 * 86400)
        var results: [StartMenuFile] = []
        for case let url as URL in entries.prefix(200) {
            guard !Task.isCancelled, ProcessInfo.processInfo.systemUptime < deadline else { break }
            guard let info = try? url.resourceValues(forKeys: Set(keys)),
                info.isRegularFile == true, info.isPackage != true, info.isSymbolicLink != true,
                let date = info.addedToDirectoryDate, date >= cutoff,
                manager.isReadableFile(atPath: url.path)
            else { continue }
            results.append(StartMenuFile(url: url, date: date))
            results.sort { $0.date == $1.date ? $0.id < $1.id : $0.date > $1.date }
            if results.count > min(limit, 10) { results.removeLast() }
        }
        return results
    }
}

/// Spotlight 한 회차의 관찰자·시간 제한 소유. 수집 완료 후 실시간 감시는 하지 않음.
@MainActor
private final class StartMenuMetadataQuery: StartMenuFileQuerying {
    private var query: NSMetadataQuery?
    private var observer: NSObjectProtocol?
    private var timeout: Task<Void, Never>?
    private var completion: (([StartMenuFile]) -> Void)?

    func start(downloads: Bool, limit: Int, completion: @escaping ([StartMenuFile]) -> Void) -> Bool {
        stop()
        let query = NSMetadataQuery()
        let home = FileManager.default.homeDirectoryForCurrentUser
        query.searchScopes = (downloads ? ["Downloads"] : ["Documents", "Desktop", "Downloads"])
            .map { home.appendingPathComponent($0).path }
        let dateKey = downloads ? "kMDItemDateAdded" : "kMDItemLastUsedDate"
        query.predicate = NSPredicate(
            format:
                "%K >= %@ AND kMDItemContentTypeTree == 'public.data' AND NOT kMDItemContentTypeTree == 'com.apple.application'",
            dateKey,
            Date().addingTimeInterval(-30 * 86400) as NSDate
        )
        query.sortDescriptors = [NSSortDescriptor(key: dateKey, ascending: false)]
        self.query = query
        self.completion = completion
        let queryID = ObjectIdentifier(query)
        observer = NotificationCenter.default.addObserver(
            forName: .NSMetadataQueryDidFinishGathering,
            object: query,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let query = self.query, ObjectIdentifier(query) == queryID else { return }
                self.finish(query, dateKey: dateKey, limit: limit)
            }
        }
        guard query.start() else {
            stop()
            return false
        }
        // start() 중 동기 완료된 쿼리에는 시간 제한을 다시 만들지 않음.
        guard self.query === query else { return true }
        timeout = Task { [weak self, weak query] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard !Task.isCancelled, let self, let query, self.query === query else { return }
            self.finish(query, dateKey: dateKey, limit: limit)
        }
        return true
    }

    private func finish(_ query: NSMetadataQuery, dateKey: String, limit: Int) {
        query.stop()
        var results: [StartMenuFile] = []
        var seen = Set<URL>()
        // 전체 결과를 복사하지 않고 최신 200개 안에서 표시 개수만 선별.
        for index in 0..<min(query.resultCount, 200) {
            guard let item = query.result(at: index) as? NSMetadataItem,
                let path = item.value(forAttribute: "kMDItemPath") as? String,
                let date = item.value(forAttribute: dateKey) as? Date
            else { continue }
            let url = URL(fileURLWithPath: path)
            guard !url.lastPathComponent.hasPrefix("."), !path.contains(".app/"),
                FileManager.default.isReadableFile(atPath: path), seen.insert(url).inserted
            else { continue }
            results.append(StartMenuFile(url: url, date: date))
            if results.count >= limit { break }
        }
        let complete = completion
        stop()
        complete?(results)
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        query?.stop()
        query = nil
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        completion = nil
    }

    deinit {
        timeout?.cancel()
        query?.stop()
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
