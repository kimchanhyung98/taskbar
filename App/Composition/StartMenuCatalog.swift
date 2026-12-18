import AppKit
import Combine
import CoreServices
import Foundation

/// 설치 경로와 표시 이름을 함께 보관하는 시작 메뉴 앱.
struct StartMenuApp: Identifiable, Equatable, Sendable {
    // 유니코드 현대 한글 초성 순서. 된소리는 같은 기본 자음 그룹에 포함.
    private static let hangulHeadings = [
        "ㄱ", "ㄱ", "ㄴ", "ㄷ", "ㄷ", "ㄹ", "ㅁ", "ㅂ", "ㅂ", "ㅅ", "ㅅ", "ㅇ", "ㅈ", "ㅈ", "ㅊ", "ㅋ", "ㅌ", "ㅍ", "ㅎ",
    ]

    let bundleID: String
    let name: String
    let url: URL
    var searchTerms: Set<String> = []
    var category: String = ""

    var id: String { bundleID }
    var categoryDisplayName: String {
        switch category {
        case "public.app-category.developer-tools": return String(localized: "Developer Tools")
        case "public.app-category.productivity", "public.app-category.business":
            return String(localized: "Productivity")
        case "public.app-category.graphics-design", "public.app-category.photography":
            return String(localized: "Design")
        case "public.app-category.music", "public.app-category.video", "public.app-category.entertainment":
            return String(localized: "Entertainment")
        case "public.app-category.utilities": return String(localized: "Utilities")
        case "public.app-category.social-networking": return String(localized: "Communication")
        default: return category.contains("games") ? String(localized: "Games") : String(localized: "Other Apps")
        }
    }
    /// 한글은 초성으로 묶고 다른 문자는 대문자, 숫자·기호는 #으로 표시.
    var heading: String {
        guard let first = name.first, first.isLetter else { return "#" }
        let letter = String(first)
        if let initial = letter.decomposedStringWithCompatibilityMapping.unicodeScalars.first,
            (0x1100...0x1112).contains(initial.value)
        {
            return Self.hangulHeadings[Int(initial.value - 0x1100)]
        }
        return letter.localizedUppercase
    }

    /// 현지화 이름이 같으면 번들 ID로 순서를 고정해 갱신 시 목록 흔들림 방지.
    static func orderedByName(_ lhs: Self, _ rhs: Self) -> Bool {
        let comparison = lhs.name.localizedStandardCompare(rhs.name)
        return comparison == .orderedSame ? lhs.bundleID < rhs.bundleID : comparison == .orderedAscending
    }

    /// 표시 이름의 완전 일치와 접두 일치를 우선하고, 나머지 이름·키워드 일치는 같은 순위로 처리.
    func searchRank(for query: String) -> Int? {
        if let range = name.localizedStandardRange(of: query) {
            if range == name.startIndex..<name.endIndex { return 0 }
            if range.lowerBound == name.startIndex { return 1 }
            return 2
        }
        return searchTerms.contains { $0.localizedStandardContains(query) } ? 2 : nil
    }

    /// 시스템이 선택한 앱의 실제 번들 ID가 요청한 ID와 일치하는지 확인.
    static func installed(bundleID: String) -> Self? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
            let app = installed(at: url), app.bundleID == bundleID
        else { return nil }
        return app
    }

    /// 선택 후 같은 경로의 앱이 교체되거나 실행 파일이 사라진 경우를 확인.
    var isStillInstalled: Bool {
        Self.installedBundle(at: url)?.id == bundleID
    }

    /// 실행 가능한 독립 앱인지 확인할 때는 Spotlight 검색어와 표시 이름을 조회하지 않음.
    private static func installedBundle(at url: URL) -> (id: String, info: [String: Any])? {
        guard url.pathExtension.lowercased() == "app",
            let info = CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as? [String: Any],
            let bundleID = info["CFBundleIdentifier"] as? String,
            !bundleID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            let packageType = info["CFBundlePackageType"] as? String,
            // Finder 전용 FNDR와 Passwords.app 등 독립 실행 가능한 XPC! 앱도 포함.
            packageType == "APPL"
                || (packageType == "XPC!" && info["XPCService"] == nil)
                || (packageType == "FNDR" && FinderTaskbarPolicy.isFinder(bundleID)),
            let executableName = info["CFBundleExecutable"] as? String, !executableName.isEmpty,
            [url.appendingPathComponent("Contents/MacOS"), url].contains(where: {
                let path = $0.appendingPathComponent(executableName).path
                var isDirectory: ObjCBool = false
                return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                    && !isDirectory.boolValue && FileManager.default.isExecutableFile(atPath: path)
            })
        else { return nil }
        return (bundleID, info)
    }

    static func installed(at url: URL) -> Self? {
        guard let (bundleID, info) = installedBundle(at: url) else { return nil }
        let item = MDItemCreateWithURL(nil, url as CFURL)
        guard let name = AppDisplayNameCache.installedDisplayName(at: url, info: info, spotlightItem: item) else {
            return nil
        }
        return Self(
            bundleID: bundleID,
            name: name,
            url: url,
            searchTerms: searchTerms(at: url, info: info, item: item),
            category: info["LSApplicationCategoryType"] as? String ?? ""
        )
    }

    /// 앱을 읽을 때 검색용 이름·키워드·Finder 태그를 수집해 입력 중에는 메모리에서만 검색.
    private static func searchTerms(at url: URL, info: [String: Any], item: MDItem?) -> Set<String> {
        let keys = ["kMDItemAlternateNames", kMDItemKeywords as String]
        let metadata = item.flatMap { MDItemCopyAttributes($0, keys as CFArray) as? [String: Any] }
        let names = [url.lastPathComponent, info["CFBundleName"] as? String, info["CFBundleDisplayName"] as? String]
        let aliases = metadata?["kMDItemAlternateNames"] as? [String] ?? []
        var terms = Set((names + aliases).compactMap(AppDisplayNameCache.sanitizedDisplayName))

        // 앱에 따라 Spotlight 키워드는 문자열 배열 또는 쉼표로 구분된 문자열.
        let rawKeywords = metadata?[kMDItemKeywords as String]
        let keywords = rawKeywords as? [String] ?? (rawKeywords as? String)?.components(separatedBy: ",") ?? []
        let tags = (try? url.resourceValues(forKeys: [.tagNamesKey]).tagNames) ?? []
        terms.formUnion(
            (keywords + tags).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        )
        return terms
    }
}

/// 앱을 찾지 못해도 고정 ID를 유지하는 표시 항목.
struct StartMenuPin: Identifiable {
    let id: String
    let application: StartMenuApp?
}

/// 설치 폴더의 앱 목록과 변경 감시를 관리하고 취소된 스캔 결과의 게시 차단.
@MainActor
final class StartMenuCatalog: ObservableObject {
    @Published private(set) var applications: [StartMenuApp] = []

    nonisolated static let standardDirectories =
        [
            "/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
        ].map { URL(fileURLWithPath: $0, isDirectory: true) } + [
            FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]

    private let directories: [URL]
    private let finderURL: URL?
    private var watchers: [String: (identity: FileIdentity, watcher: DirectoryWatcher)] = [:]
    private var folderEvents: CatalogFolderEvents?
    private var streamRoots: [String: FileIdentity] = [:]
    private var eventDirectories: Set<String> = []
    private var resolvedApplications: [String: StartMenuPin] = [:]
    private var refreshTask: Task<Void, Never>?
    private var started = false

    convenience init() {
        self.init(
            directories: Self.standardDirectories,
            finderURL: NSWorkspace.shared.urlForApplication(withBundleIdentifier: FinderTaskbarPolicy.bundleID)
        )
    }

    init(directories: [URL], finderURL: URL? = nil) {
        self.directories = directories
        self.finderURL = finderURL
    }

    /// 중복 감시 없이 최초 목록 스캔 시작.
    func start() {
        guard !started else { return }
        started = true
        watchAndRefresh()
    }

    /// 폴더 감시와 진행 중 스캔을 해제하고 별도 경로 조회 캐시 무효화.
    func stop() {
        started = false
        for entry in watchers.values { entry.watcher.stop() }
        watchers.removeAll()
        folderEvents = nil
        streamRoots.removeAll()
        eventDirectories.removeAll()
        refreshTask?.cancel()
        refreshTask = nil
        resolvedApplications.removeAll()
    }

    /// 별도 경로의 앱 조회 결과도 무효화한 뒤 현재 실행 중인 카탈로그 재조회.
    func refresh() {
        resolvedApplications.removeAll()
        watchAndRefresh()
    }

    /// 번들 ID별 첫 설치 경로를 유지하고 검색 순위가 같으면 표시 이름순으로 반환.
    func matching(_ query: String, including additionalApps: [StartMenuApp] = []) -> [StartMenuApp] {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return applications }
        var seen = Set<String>()
        var matches: [(app: StartMenuApp, rank: Int)] = []
        for app in applications + additionalApps where seen.insert(app.bundleID).inserted {
            if let rank = app.searchRank(for: text) { matches.append((app, rank)) }
        }
        return matches.sorted {
            $0.rank == $1.rank ? StartMenuApp.orderedByName($0.app, $1.app) : $0.rank < $1.rank
        }.map(\.app)
    }

    /// 저장한 고정 순서를 유지하며 찾지 못한 앱도 빈 항목으로 보존.
    func pinnedApplications(_ bundleIDs: [String]) -> [StartMenuPin] {
        bundleIDs.map { StartMenuPin(id: $0, application: application(bundleID: $0)) }
    }

    /// 카탈로그에 없는 고정 앱·최근 앱도 실행 가능한 위치에서 조회.
    func application(bundleID: String) -> StartMenuApp? {
        if let app = applications.first(where: { $0.bundleID == bundleID }) { return app }
        if let resolved = resolvedApplications[bundleID] { return resolved.application }
        let matching = StartMenuApp.installed(bundleID: bundleID)
        resolvedApplications[bundleID] = StartMenuPin(id: bundleID, application: matching)
        return matching
    }

    /// 이전 스캔을 취소하고 최신 스캔만 목록·감시 경로에 반영.
    private func watchAndRefresh() {
        guard started else { return }
        refreshTask?.cancel()
        let directories = self.directories
        refreshTask = Task { [finderURL] in
            let result = await Self.scanResult(directories: directories, finderURL: finderURL)
            guard !Task.isCancelled else { return }
            let addedWatch = updateWatchers(result)
            resolvedApplications.removeAll()
            if applications != result.applications { applications = result.applications }
            // 폴더를 읽고 새 감시자를 연결하는 사이에 발생한 설치·삭제를 확인.
            if addedWatch { watchAndRefresh() }
        }
    }

    /// 같은 경로의 폴더가 교체되면 새 파일을 감시하고, 변하지 않은 폴더의 대기 중 이벤트는 유지.
    private func updateWatchers(_ result: ScanResult) -> Bool {
        let paths = result.watchPaths
        for (path, entry) in watchers where paths[path] != entry.identity {
            entry.watcher.stop()
            watchers.removeValue(forKey: path)
        }
        var addedWatch = false
        for (path, identity) in paths where watchers[path] == nil {
            if let watcher = DirectoryWatcher(path: path, onChange: { [weak self] in self?.watchAndRefresh() }) {
                watchers[path] = (identity, watcher)
                addedWatch = true
            }
        }
        // 하위 폴더 수와 관계없이 FSEvents 스트림 하나만 사용하고 패키지 내부의 일반 변경은 무시.
        if streamRoots != result.streamRoots || (folderEvents == nil && !result.streamRoots.isEmpty) {
            folderEvents = CatalogFolderEvents(roots: Array(result.streamRoots.keys)) { [weak self] paths, mustRescan in
                guard let self else { return }
                if mustRescan
                    || paths.contains(where: {
                        self.eventDirectories.contains(URL(fileURLWithPath: $0).standardizedFileURL.path)
                    })
                {
                    self.watchAndRefresh()
                }
            }
            streamRoots = result.streamRoots
            addedWatch = addedWatch || folderEvents != nil
        }
        let addedDirectory = !result.eventDirectories.isSubset(of: eventDirectories)
        eventDirectories = result.eventDirectories
        return addedWatch || addedDirectory
    }

    /// 메인 액터 밖에서 지정한 폴더 우선순위에 따라 앱 목록 조회.
    nonisolated static func scan(directories: [URL]) async -> [StartMenuApp] {
        await scanResult(directories: directories).applications
    }

    private struct FileIdentity: Equatable {
        let device: dev_t
        let inode: ino_t

        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
        }
    }

    private struct ScanResult {
        var applications: [StartMenuApp] = []
        var watchPaths: [String: FileIdentity] = [:]

        var streamRoots: [String: FileIdentity] = [:]
        var eventDirectories: Set<String> = []

        /// 설치 폴더가 아직 없으면 상위 폴더에서 생성 감지. 생성되면 그 설치 폴더만 재귀 감시.
        mutating func watchRoot(_ url: URL) {
            var path = url.standardizedFileURL.path
            if let identity = FileIdentity(path: path) {
                streamRoots[url.resolvingSymlinksInPath().standardizedFileURL.path] = identity
                watchPaths[path] = identity
                return
            }
            while watchPaths[path] == nil {
                if let identity = FileIdentity(path: path) {
                    watchPaths[path] = identity
                    return
                }
                guard path != "/" else { return }
                path = (path as NSString).deletingLastPathComponent
            }
        }

        mutating func watchIncompleteBundle(_ url: URL) {
            for path in [url, url.appendingPathComponent("Contents"), url.appendingPathComponent("Contents/MacOS")] {
                eventDirectories.insert(path.standardizedFileURL.path)
            }
        }
    }

    /// 명시한 폴더의 직속 앱을 먼저 읽고 일반 하위 폴더를 너비 우선으로 탐색.
    nonisolated private static func scanResult(directories: [URL], finderURL: URL? = nil) async -> ScanResult {
        var result = ScanResult()
        var byID: [String: StartMenuApp] = [:]
        // 일반 응용 프로그램 폴더 밖에 설치되는 Finder도 전체 앱과 검색에 포함.
        if let finderURL, let finder = StartMenuApp.installed(at: finderURL),
            FinderTaskbarPolicy.isFinder(finder.bundleID)
        {
            byID[finder.bundleID] = finder
        }
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey]
        for root in directories { result.watchRoot(root) }
        var pending = directories.map { $0.resolvingSymlinksInPath() }
        var visited = Set<String>()
        var index = 0
        while index < pending.count {
            guard !Task.isCancelled else { return result }
            let directory = pending[index]
            index += 1
            let path = directory.standardizedFileURL.path
            guard visited.insert(path).inserted else { continue }
            result.eventDirectories.insert(path)
            guard
                let urls = try? FileManager.default.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: Array(keys),
                    options: [.skipsHiddenFiles]
                )
            else { continue }
            // 파일 시스템 열거 순서와 무관하게 같은 폴더 안의 앱 선택을 고정.
            for url in urls.sorted(by: { $0.path < $1.path }) {
                guard !Task.isCancelled else { return result }
                let values = try? url.resourceValues(forKeys: keys)
                if url.pathExtension.lowercased() == "app" {
                    // Safari.app처럼 설치된 앱을 가리키는 링크도 기존 경로로 열 수 있게 유지.
                    if let app = StartMenuApp.installed(at: url) {
                        if byID[app.bundleID] == nil { byID[app.bundleID] = app }
                    } else if values?.isDirectory == true, values?.isSymbolicLink == false {
                        result.watchIncompleteBundle(url)
                    }
                } else if values?.isDirectory == true, values?.isPackage == false, values?.isSymbolicLink == false {
                    pending.append(url)
                }
            }
        }
        result.applications = byID.values.sorted(by: StartMenuApp.orderedByName)
        return result
    }
}

/// 설치 루트 아래의 변경을 디렉터리 단위로 배치 수신. 폴더별 파일 서술자를 열지 않음.
private final class CatalogFolderEvents {
    private final class Handler {
        let notify: ([String], Bool) -> Void
        init(_ notify: @escaping ([String], Bool) -> Void) { self.notify = notify }
    }

    private let stream: FSEventStreamRef

    init?(roots: [String], onChange: @escaping ([String], Bool) -> Void) {
        guard !roots.isEmpty else { return nil }
        let handler = Handler(onChange)
        defer { withExtendedLifetime(handler) {} }
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(handler).toOpaque(),
            retain: { pointer in
                if let pointer { _ = Unmanaged<Handler>.fromOpaque(pointer).retain() }
                return pointer
            },
            release: { Unmanaged<Handler>.fromOpaque($0!).release() },
            copyDescription: nil
        )
        let flags = UInt32(kFSEventStreamCreateFlagUseCFTypes)
        guard
            let stream = FSEventStreamCreate(
                nil,
                { _, info, count, paths, flags, _ in
                    guard let info else { return }
                    let paths = Unmanaged<NSArray>.fromOpaque(paths).takeUnretainedValue() as! [String]
                    let dropped = UInt32(kFSEventStreamEventFlagUserDropped | kFSEventStreamEventFlagKernelDropped)
                    let mustRescan = (0..<count).contains { flags[$0] & dropped != 0 }
                    Unmanaged<Handler>.fromOpaque(info).takeUnretainedValue().notify(paths, mustRescan)
                },
                &context,
                roots as CFArray,
                FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                0.3,
                flags
            )
        else { return nil }
        FSEventStreamSetDispatchQueue(stream, .main)
        guard FSEventStreamStart(stream) else {
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return nil
        }
        self.stream = stream
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
