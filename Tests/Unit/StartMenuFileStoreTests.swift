import XCTest

@testable import Taskbar

@MainActor
final class StartMenuFileStoreTests: XCTestCase {
    private func file(_ name: String = "sample.txt") -> StartMenuFile {
        StartMenuFile(url: URL(fileURLWithPath: "/test/\(name)"), date: Date())
    }

    func testRecentFilesStopBeforeTryingDownloads() {
        let query = StartMenuFileQueryStub()
        let store = StartMenuFileStore(
            metadata: query,
            readDownloads: { _, _ in
                XCTFail("최근 파일이 있으면 폴더를 읽지 않음")
                return []
            }
        )
        store.load(source: .files, limit: 2)
        XCTAssertTrue(store.isLoading)
        let files = [file("first.txt"), file("second.txt"), file("extra.txt")]
        query.complete(0, files: files)
        XCTAssertEqual(store.files, Array(files.prefix(2)))
        XCTAssertEqual(store.state.source, .files)
        XCTAssertFalse(store.isLoading)
        XCTAssertEqual(query.requests.count, 1)
    }

    func testEmptyRecentFilesTryDownloadsWithoutPublishingAnEmptyCompletedState() {
        let query = StartMenuFileQueryStub()
        let store = StartMenuFileStore(metadata: query)
        store.load(source: .files, limit: 3)
        query.complete(0, files: [])
        XCTAssertTrue(store.isLoading)
        XCTAssertEqual(query.requests.map(\.downloads), [false, true])
        let download = file()
        query.complete(1, files: [download])
        XCTAssertEqual(store.files, [download])
        XCTAssertEqual(store.state.source, .downloads)
        XCTAssertFalse(store.isLoading)
    }

    func testMissingIndexUsesDirectoryAndEmptyDirectoryAllowsRecentApps() async {
        for files in [[file()], []] {
            let query = StartMenuFileQueryStub()
            let store = StartMenuFileStore(metadata: query, readDownloads: { _, _ in files })
            store.load(source: .files, limit: 5)
            query.complete(0, files: [])
            query.complete(1, files: [])
            await waitForLoad(store)
            XCTAssertEqual(store.files, files)
            XCTAssertEqual(store.state.source, .downloads)
            let layout = StartMenuRecentLayout(
                source: .files,
                limit: 5,
                availableApps: 5,
                fileCount: store.files.count,
                isLoading: store.isLoading
            )
            XCTAssertEqual(layout.appCount, files.isEmpty ? 5 : 0)
        }
    }

    func testQueryStartFailureAlsoFallsBackToDirectory() async {
        let query = StartMenuFileQueryStub()
        query.canStart = false
        let download = file()
        let store = StartMenuFileStore(metadata: query, readDownloads: { _, _ in [download] })
        store.load(source: .files, limit: 4)
        await waitForLoad(store)
        XCTAssertEqual(query.requests.map(\.downloads), [false, true])
        XCTAssertEqual(store.files, [download])
    }

    func testDownloadsSelectionSkipsRecentQueryAndAppsSelectionReadsNothing() {
        let query = StartMenuFileQueryStub()
        let store = StartMenuFileStore(metadata: query)
        store.load(source: .apps, limit: 5)
        store.load(source: .files, limit: 0)
        XCTAssertTrue(query.requests.isEmpty)
        store.load(source: .downloads, limit: 99)
        XCTAssertEqual(query.requests.map(\.downloads), [true])
        XCTAssertEqual(query.requests.first?.limit, 10)
    }

    func testLateResultsCannotReplaceNewSourceOrReopenClosedMenu() {
        let query = StartMenuFileQueryStub()
        let store = StartMenuFileStore(metadata: query)
        store.load(source: .files, limit: 5)
        store.load(source: .downloads, limit: 2)
        query.complete(0, files: [file("old.txt")])
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertTrue(store.isLoading)
        query.complete(1, files: [file("current.txt")])
        XCTAssertEqual(store.files.first?.name, "current.txt")
        store.stop()
        query.complete(1, files: [file("late.txt")])
        XCTAssertTrue(store.files.isEmpty)
        XCTAssertFalse(store.isLoading)
    }

    func testClosingMenuCancelsDirectoryResult() async {
        let query = StartMenuFileQueryStub()
        query.canStart = false
        let started = expectation(description: "폴더 조회 시작")
        let finished = expectation(description: "폴더 조회 종료")
        let gate = DispatchSemaphore(value: 0)
        let download = file()
        let store = StartMenuFileStore(
            metadata: query,
            readDownloads: { _, _ in
                started.fulfill()
                gate.wait()
                finished.fulfill()
                return [download]
            }
        )
        store.load(source: .downloads, limit: 5)
        await fulfillment(of: [started], timeout: 2)
        store.stop()
        gate.signal()
        await fulfillment(of: [finished], timeout: 2)
        await Task.yield()
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.files.isEmpty)
    }

    func testMixedItemsFillMissingFilesWithoutChangingQueryLimit() {
        for limit in 1...10 {
            for apps in 0...10 {
                let loading = StartMenuRecentLayout(
                    source: .appsAndFiles,
                    limit: limit,
                    availableApps: apps,
                    fileCount: 0,
                    isLoading: true
                )
                for count in 0...loading.fileLimit {
                    let complete = StartMenuRecentLayout(
                        source: .appsAndFiles,
                        limit: limit,
                        availableApps: apps,
                        fileCount: count,
                        isLoading: false
                    )
                    XCTAssertEqual(complete.fileLimit, loading.fileLimit, "파일 완료 때문에 재조회하지 않음")
                    XCTAssertEqual(complete.appCount, min(apps, limit - count))
                    XCTAssertLessThanOrEqual(complete.appCount + count, limit)
                }
            }
        }
    }

    func testDirectoryFallbackReadsOnlyRegularTopLevelFilesAndHonorsLimit() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["a.txt", "b.txt", ".hidden.txt"] {
            try Data().write(to: directory.appendingPathComponent(name))
        }
        let package = directory.appendingPathComponent("Nested.app")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data().write(to: package.appendingPathComponent("inside.txt"))
        try FileManager.default.createSymbolicLink(
            at: directory.appendingPathComponent("link.txt"),
            withDestinationURL: directory.appendingPathComponent("a.txt")
        )
        let all = StartMenuFileStore.scanDownloads(directory, limit: 10)
        XCTAssertEqual(Set(all.map(\.name)), ["a.txt", "b.txt"])
        XCTAssertEqual(StartMenuFileStore.scanDownloads(directory, limit: 1).count, 1)
        XCTAssertTrue(StartMenuFileStore.scanDownloads(directory.appendingPathComponent("missing"), limit: 5).isEmpty)
    }

    private func waitForLoad(_ store: StartMenuFileStore) async {
        for _ in 0..<200 where store.isLoading { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertFalse(store.isLoading)
    }
}

@MainActor
final class StartMenuFileQueryStub: StartMenuFileQuerying {
    struct Request {
        let downloads: Bool
        let limit: Int
        let completion: ([StartMenuFile]) -> Void
    }
    var requests: [Request] = []
    var canStart = true
    func start(downloads: Bool, limit: Int, completion: @escaping ([StartMenuFile]) -> Void) -> Bool {
        requests.append(Request(downloads: downloads, limit: limit, completion: completion))
        return canStart
    }
    func stop() {}
    func complete(_ index: Int, files: [StartMenuFile]) { requests[index].completion(files) }
}
