import XCTest

@testable import Taskbar

/// macOS 12 로그인 항목의 조회·중복 추가·삭제·실패 조건 검증.
/// 실제 CoreServices 목록은 수정하지 않고 메모리 목록으로 대체.
final class LaunchAtLoginServiceTests: XCTestCase {
    private let app = URL(fileURLWithPath: "/Applications/Taskbar.app")
    private let otherApp = URL(fileURLWithPath: "/Applications/Safari.app")

    // MARK: - 로그인 항목 상태 조회

    func testUnavailableListReadsUnsupportedAndRefusesToWrite() {
        let list = LoginItemListStub(urls: nil)
        let backend = LegacyLoginItemBackend(list: list, bundleURL: app)

        XCTAssertEqual(backend.readState(), .unsupported)
        XCTAssertThrowsError(try backend.setEnabled(true))
        XCTAssertTrue(list.inserted.isEmpty)
    }

    func testReadsOnOnlyWhenThisBundleIsListed() {
        XCTAssertEqual(
            LegacyLoginItemBackend(list: LoginItemListStub(urls: []), bundleURL: app).readState(),
            .off
        )
        XCTAssertEqual(
            LegacyLoginItemBackend(list: LoginItemListStub(urls: [otherApp]), bundleURL: app).readState(),
            .off
        )
        XCTAssertEqual(
            LegacyLoginItemBackend(list: LoginItemListStub(urls: [otherApp, app]), bundleURL: app).readState(),
            .on
        )
    }

    func testReadTreatsTrailingSlashVariantAsTheSameBundle() {
        // 경로 끝의 슬래시 차이로 이미 등록된 로그인 항목을 놓치지 않도록 확인.
        let listed = URL(fileURLWithPath: "/Applications/Taskbar.app/")
        XCTAssertEqual(
            LegacyLoginItemBackend(list: LoginItemListStub(urls: [listed]), bundleURL: app).readState(),
            .on
        )
    }

    // MARK: - 로그인 항목 등록·해제

    func testEnableInsertsOnceAndIsIdempotent() throws {
        let list = LoginItemListStub(urls: [otherApp])
        let backend = LegacyLoginItemBackend(list: list, bundleURL: app)

        try backend.setEnabled(true)
        try backend.setEnabled(true)

        XCTAssertEqual(list.inserted, [app])
        XCTAssertEqual(backend.readState(), .on)
    }

    func testDisableRemovesEveryMatchingEntryAndLeavesOthersAlone() throws {
        let duplicate = URL(fileURLWithPath: "/Applications/Taskbar.app/")
        let list = LoginItemListStub(urls: [app, otherApp, duplicate])
        let backend = LegacyLoginItemBackend(list: list, bundleURL: app)

        try backend.setEnabled(false)

        XCTAssertEqual(list.removed, [app, duplicate])
        XCTAssertEqual(list.urls, [otherApp])
        XCTAssertEqual(backend.readState(), .off)
    }

    func testDisableWhenNotListedIsANoOp() throws {
        let list = LoginItemListStub(urls: [otherApp])
        let backend = LegacyLoginItemBackend(list: list, bundleURL: app)

        try backend.setEnabled(false)

        XCTAssertTrue(list.removed.isEmpty)
        XCTAssertTrue(list.inserted.isEmpty)
    }

    func testListErrorsPropagateUnchanged() {
        let list = LoginItemListStub(urls: [])
        list.error = LaunchAtLoginError.writeFailed
        let backend = LegacyLoginItemBackend(list: list, bundleURL: app)

        XCTAssertThrowsError(try backend.setEnabled(true)) { error in
            guard case LaunchAtLoginError.writeFailed = error else {
                return XCTFail("unexpected error \(error)")
            }
        }
    }

    // MARK: - 앱 경로 일치 판정

    func testMatcherIgnoresTrailingSlashAndNormalizesPath() {
        XCTAssertTrue(
            LoginItemURLMatcher.matches(
                URL(fileURLWithPath: "/Applications/Taskbar.app/"),
                URL(fileURLWithPath: "/Applications/Taskbar.app")
            )
        )
        XCTAssertTrue(
            LoginItemURLMatcher.matches(
                URL(fileURLWithPath: "/Applications/Utilities/../Taskbar.app"),
                URL(fileURLWithPath: "/Applications/Taskbar.app")
            )
        )
    }

    func testMatcherRejectsOtherBundlesAndLookalikePrefixes() {
        XCTAssertFalse(LoginItemURLMatcher.matches(app, otherApp))
        // 경로의 접두사만 같은 다른 앱 번들은 제외.
        XCTAssertFalse(
            LoginItemURLMatcher.matches(
                URL(fileURLWithPath: "/Applications/Taskbar.app"),
                URL(fileURLWithPath: "/Applications/Taskbar.app.bak")
            )
        )
    }

    // MARK: - 백엔드에 상태 조회·변경 전달

    @MainActor
    func testServiceReadsAndWritesThroughTheInjectedBackend() async throws {
        let list = LoginItemListStub(urls: [app])
        let service = LaunchAtLoginService(backend: LegacyLoginItemBackend(list: list, bundleURL: app))

        let state = await service.currentState()
        XCTAssertEqual(state, .on)

        try service.setEnabled(false)
        XCTAssertEqual(list.removed, [app])
        let after = await service.currentState()
        XCTAssertEqual(after, .off)
    }
}

private final class LoginItemListStub: LoginItemListing, @unchecked Sendable {
    var urls: [URL]?
    var inserted: [URL] = []
    var removed: [URL] = []
    var error: Error?

    init(urls: [URL]?) {
        self.urls = urls
    }

    func itemURLs() -> [URL]? { urls }

    func insert(_ url: URL) throws {
        if let error { throw error }
        inserted.append(url)
        urls?.append(url)
    }

    func remove(_ url: URL) throws {
        if let error { throw error }
        removed.append(url)
        urls?.removeAll { $0 == url }
    }
}
