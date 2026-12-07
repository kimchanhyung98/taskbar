import Combine
import CoreServices
import XCTest

@testable import Taskbar

@MainActor
final class StartMenuCatalogTests: XCTestCase {
    private func folder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    /// 실행 권한과 번들 메타데이터만 가진 임시 앱으로 설치·불완전 복사 상태 재현.
    @discardableResult
    private func fixture(
        in directory: URL,
        name: String,
        bundleID: String?,
        packageType: String = "APPL",
        executable: Bool = true
    ) throws -> URL {
        let app = directory.appendingPathComponent(name + ".app", isDirectory: true)
        let contents = app.appendingPathComponent("Contents", isDirectory: true)
        let bin = contents.appendingPathComponent("MacOS", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        var info = ["CFBundlePackageType": packageType, "CFBundleName": name, "CFBundleExecutable": "fixture"]
        info["CFBundleIdentifier"] = bundleID
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: contents.appendingPathComponent("Info.plist"))
        if executable {
            let binary = bin.appendingPathComponent("fixture")
            try Data().write(to: binary)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        }
        return app
    }

    func testKoreanAppsShareHeadingsByInitialConsonant() {
        let names = ["디스크 유틸리티", "날씨", "계산기", "나의 찾기", "꿀뷰", "도서", "단축어"]
        let url = URL(fileURLWithPath: "/Applications")
        let apps = names.map { StartMenuApp(bundleID: $0, name: $0, url: url) }.sorted(by: StartMenuApp.orderedByName)

        XCTAssertEqual(apps.map(\.heading), ["ㄱ", "ㄱ", "ㄴ", "ㄴ", "ㄷ", "ㄷ", "ㄷ"])
        for name in ["날씨".decomposedStringWithCanonicalMapping, "ㄴ 메모"] {
            XCTAssertEqual(StartMenuApp(bundleID: name, name: name, url: url).heading, "ㄴ")
        }
    }

    func testDefaultCatalogListsFinderAndFindsItWithoutPinsOrRecents() async throws {
        let catalog = StartMenuCatalog()
        let loaded = expectation(description: "Installed apps loaded")
        let observation = catalog.$applications.dropFirst().first().sink { _ in loaded.fulfill() }
        catalog.start()
        defer {
            observation.cancel()
            catalog.stop()
        }
        await fulfillment(of: [loaded], timeout: 10)

        let entries = catalog.applications.filter { FinderTaskbarPolicy.isFinder($0.bundleID) }
        let finder = try XCTUnwrap(entries.first)
        XCTAssertEqual(entries.count, 1)
        XCTAssertEqual(
            catalog.matching(finder.name.lowercased()).filter { FinderTaskbarPolicy.isFinder($0.bundleID) },
            entries
        )
    }

    func testScansAppsInDirectoryPriorityOrderAndSortsByName() async throws {
        let first = try folder()
        let second = try folder()
        let chosen = try fixture(in: first, name: "Éditor", bundleID: "example.editor")
        try fixture(in: second, name: "Duplicate", bundleID: "example.editor")
        try fixture(in: second, name: "Browser", bundleID: "example.browser")
        try fixture(in: second, name: "Wrong type", bundleID: "example.plugin", packageType: "BNDL")
        try fixture(in: second, name: "Wrong Finder identity", bundleID: "example.finder", packageType: "FNDR")
        try fixture(in: second, name: "No identifier", bundleID: nil)
        try fixture(in: second, name: "No executable", bundleID: "example.broken", executable: false)
        let catalog = StartMenuCatalog(directories: [first, second])
        let loaded = expectation(description: "Valid applications published")
        let observation = catalog.$applications.dropFirst().sink { _ in loaded.fulfill() }
        catalog.start()
        defer {
            observation.cancel()
            catalog.stop()
        }
        await fulfillment(of: [loaded], timeout: 5)
        XCTAssertEqual(catalog.applications.map(\.bundleID), ["example.browser", "example.editor"])
        XCTAssertEqual(
            catalog.application(bundleID: "example.editor")?.url.resolvingSymlinksInPath().path,
            chosen.resolvingSymlinksInPath().path
        )
        let matches = catalog.matching("  editor ")
        XCTAssertEqual(matches.map(\.bundleID), ["example.editor"])
        XCTAssertEqual(matches.first?.url.resolvingSymlinksInPath().path, chosen.resolvingSymlinksInPath().path)
        XCTAssertEqual(catalog.matching("   "), catalog.applications)
        XCTAssertTrue(catalog.matching("example.browser").isEmpty)
        XCTAssertEqual(catalog.applications.map(\.heading), ["B", "É"])
    }

    func testFindsNestedAppsWithoutEnteringPackagesHiddenFoldersOrLinkedDirectories() async throws {
        let root = try folder()
        let vendor = root.appendingPathComponent("Acme/Suite")
        let utilities = root.appendingPathComponent("Utilities")
        let host = try fixture(in: vendor, name: "Studio", bundleID: "example.studio")
        try fixture(in: host.appendingPathComponent("Contents/Helpers"), name: "Agent", bundleID: "example.agent")
        try fixture(in: vendor.appendingPathComponent("Plugin.bundle"), name: "Tool", bundleID: "example.plugin-tool")
        try fixture(in: root.appendingPathComponent(".installing"), name: "Staged", bundleID: "example.staged")

        let outside = try folder()
        try fixture(in: outside, name: "Outside", bundleID: "example.outside")
        let target = try fixture(in: outside, name: "Installed", bundleID: "example.linked-app")
        let appLink = vendor.appendingPathComponent("Browser.app")
        try FileManager.default.createSymbolicLink(at: appLink, withDestinationURL: target)
        try FileManager.default.createSymbolicLink(at: vendor.appendingPathComponent("Loop"), withDestinationURL: root)
        try FileManager.default.createSymbolicLink(
            at: vendor.appendingPathComponent("Link"),
            withDestinationURL: outside
        )

        try fixture(in: vendor, name: "Copy", bundleID: "example.utility")
        let preferred = try fixture(in: utilities, name: "Utility", bundleID: "example.utility")
        let apps = await StartMenuCatalog.scan(directories: [root, utilities])
        XCTAssertEqual(apps.map(\.bundleID).sorted(), ["example.linked-app", "example.studio", "example.utility"])
        XCTAssertEqual(
            apps.first { $0.bundleID == "example.linked-app" }?.url.lastPathComponent,
            appLink.lastPathComponent
        )
        let utility = try XCTUnwrap(apps.first { $0.bundleID == "example.utility" })
        XCTAssertEqual(utility.url.resolvingSymlinksInPath().path, preferred.resolvingSymlinksInPath().path)

        let linkedRoot = outside.appendingPathComponent("Applications")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: root)
        let fromLinkedRoot = await StartMenuCatalog.scan(directories: [linkedRoot, utilities])
        XCTAssertEqual(fromLinkedRoot.map(\.bundleID), apps.map(\.bundleID))
    }

    func testStandaloneAppWithPasswordsPackageTypeIsIncludedWhileXPCServiceIsExcluded() async throws {
        let root = try folder()
        try fixture(in: root, name: "Passwords", bundleID: "example.passwords", packageType: "XPC!")
        let service = try fixture(in: root, name: "Agent", bundleID: "example.agent", packageType: "XPC!")
        let plist = service.appendingPathComponent("Contents/Info.plist")
        var info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        )
        info["XPCService"] = ["ServiceType": "Application"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        let apps = await StartMenuCatalog.scan(directories: [root])
        XCTAssertEqual(apps.map(\.bundleID), ["example.passwords"])
    }

    func testSearchIncludesVisibleAppsOutsideScanAndKeepsOneResultPerBundleID() async throws {
        let scanned = try folder()
        let outside = try folder()
        try fixture(in: scanned, name: "Zulu Editor", bundleID: "example.zulu")
        let externalURL = try fixture(in: outside, name: "Alpha Éditor", bundleID: "example.alpha")
        let external = try XCTUnwrap(StartMenuApp.installed(at: externalURL))
        let catalog = StartMenuCatalog(directories: [scanned])
        let loaded = expectation(description: "Scanned editor appears")
        let observation = catalog.$applications.dropFirst().sink { _ in loaded.fulfill() }
        catalog.start()
        defer {
            observation.cancel()
            catalog.stop()
        }
        await fulfillment(of: [loaded], timeout: 5)
        let scannedApp = try XCTUnwrap(catalog.applications.first)
        let visibleApps = [scannedApp, external, external]
        XCTAssertEqual(catalog.matching("  editor ", including: visibleApps), [external, scannedApp])
        XCTAssertEqual(catalog.matching("   ", including: visibleApps), [scannedApp])
        XCTAssertTrue(catalog.matching("example.alpha", including: visibleApps).isEmpty)
    }

    func testSearchRanksExactDisplayNameThenPrefixThenOtherMatches() {
        let url = URL(fileURLWithPath: "/Applications")
        let exact = StartMenuApp(bundleID: "exact", name: "ÉDITOR", url: url)
        let prefixA = StartMenuApp(bundleID: "prefix.a", name: "Éditor Alpha", url: url)
        let prefixZ = StartMenuApp(bundleID: "prefix.z", name: "Editor Zulu", url: url)
        let byKeyword = StartMenuApp(bundleID: "keyword", name: "Alpha", url: url, searchTerms: ["editor"])
        let substring = StartMenuApp(bundleID: "substring", name: "Beta Editor", url: url)
        let unrelated = StartMenuApp(bundleID: "other", name: "Gamma", url: url)
        let apps = [substring, prefixZ, byKeyword, exact, unrelated, prefixA, exact]
        let catalog = StartMenuCatalog(directories: [])

        XCTAssertEqual(
            catalog.matching("  eDiToR\n", including: apps),
            [exact, prefixA, prefixZ, byKeyword, substring]
        )
        XCTAssertTrue(catalog.matching("  ", including: apps).isEmpty)
    }

    func testSearchFindsTheSameAppByFileNameBundleNamesAndFinderTag() async throws {
        let root = try folder()
        let app = try fixture(in: root, name: "KakaoTalk", bundleID: "example.messenger")
        let plist = app.appendingPathComponent("Contents/Info.plist")
        var info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        )
        info["CFBundleDisplayName"] = "카카오톡"
        info["CFBundleName"] = "TalkClient"
        try PropertyListSerialization.data(fromPropertyList: info, format: .binary, options: 0).write(to: plist)
        try (app as NSURL).setResourceValue(["업무 메신저"], forKey: .tagNamesKey)

        let catalog = StartMenuCatalog(directories: [root])
        let loaded = expectation(description: "App and search terms loaded")
        let observation = catalog.$applications.dropFirst().first().sink { _ in loaded.fulfill() }
        catalog.start()
        defer {
            observation.cancel()
            catalog.stop()
        }
        await fulfillment(of: [loaded], timeout: 5)
        for query in ["kakao", "카카오톡", "talkclient", "메신저"] {
            XCTAssertEqual(catalog.matching(query).map(\.bundleID), ["example.messenger"], query)
        }
    }

    func testWatchesCreationOfMissingApplicationsDirectoryAndRemovalOfApp() async throws {
        let root = try folder()
        let directory = root.appendingPathComponent("Applications", isDirectory: true)
        let catalog = StartMenuCatalog(directories: [directory])
        let pinIDs = ["example.watched", "example.other-missing-pin"]
        let installed = expectation(description: "Newly installed application appears")
        let removed = expectation(description: "Uninstalled application disappears")
        var observedInstallation = false
        let observation = catalog.$applications.sink { apps in
            if !observedInstallation && apps.contains(where: { $0.bundleID == "example.watched" }) {
                observedInstallation = true
                installed.fulfill()
            } else if observedInstallation && apps.isEmpty {
                removed.fulfill()
            }
        }
        catalog.start()
        defer {
            observation.cancel()
            catalog.stop()
        }
        let app = try fixture(in: directory, name: "Watch", bundleID: "example.watched")
        await fulfillment(of: [installed], timeout: 5)
        XCTAssertEqual(catalog.pinnedApplications(pinIDs).first?.application?.name, "Watch")
        try FileManager.default.removeItem(at: app)
        await fulfillment(of: [removed], timeout: 5)
        let missing = catalog.pinnedApplications(pinIDs)
        XCTAssertEqual(missing.map(\.id), pinIDs)
        XCTAssertTrue(missing.allSatisfy { $0.application == nil })
        XCTAssertTrue(catalog.matching("Watch", including: missing.compactMap(\.application)).isEmpty)

        let reinstalled = expectation(description: "Reinstalled application appears")
        let restored = catalog.$applications.filter { $0.contains { $0.bundleID == pinIDs[0] } }.first().sink { _ in
            reinstalled.fulfill()
        }
        defer { restored.cancel() }
        try fixture(in: directory, name: "Restored Watch", bundleID: pinIDs[0])
        await fulfillment(of: [reinstalled], timeout: 5)
        let visible = catalog.pinnedApplications(pinIDs)
        XCTAssertEqual(visible.map(\.id), pinIDs)
        XCTAssertEqual(visible.first?.application?.name, "Restored Watch")
        XCTAssertNil(visible.last?.application)
    }

    func testWatchesNewFolderAndRemovalsInsideVendorDirectory() async throws {
        let root = try folder()
        let vendor = root.appendingPathComponent("Acme")
        try fixture(in: vendor, name: "Studio", bundleID: "example.studio")
        let catalog = StartMenuCatalog(directories: [root])
        let scanned = expectation(description: "Existing vendor app found")
        let installed = expectation(description: "App in newly created suite folder found")
        let removed = expectation(description: "Removal in suite folder observed")
        var sawInstallation = false
        let observation = catalog.$applications.dropFirst().sink { apps in
            switch apps.map(\.bundleID) {
            case ["example.studio"]:
                if sawInstallation { removed.fulfill() } else { scanned.fulfill() }
            case ["example.new", "example.studio"]:
                sawInstallation = true
                installed.fulfill()
            default:
                break
            }
        }
        catalog.start()
        defer {
            catalog.stop()
            observation.cancel()
        }
        await fulfillment(of: [scanned], timeout: 5)
        // 감시 등록 직후의 재검사가 끝난 뒤 상위 설치 폴더에는 손대지 않고 변경.
        try await Task.sleep(nanoseconds: 600_000_000)
        let app = try fixture(in: vendor.appendingPathComponent("Suite"), name: "New", bundleID: "example.new")
        await fulfillment(of: [installed], timeout: 5)
        try await Task.sleep(nanoseconds: 600_000_000)
        try FileManager.default.removeItem(at: app)
        await fulfillment(of: [removed], timeout: 5)
    }

    func testRescanReadsChangedIdentityNameAndExecutableAtTheSamePath() async throws {
        let root = try folder()
        let app = try fixture(in: root, name: "Original", bundleID: "example.original")
        let before = await StartMenuCatalog.scan(directories: [root])
        XCTAssertEqual(before.first?.name, "Original")
        let plist = app.appendingPathComponent("Contents/Info.plist")
        var info = try XCTUnwrap(
            PropertyListSerialization.propertyList(from: Data(contentsOf: plist), format: nil) as? [String: Any]
        )
        info["CFBundleIdentifier"] = "example.replacement"
        info["CFBundleName"] = "Replacement"
        info["CFBundleExecutable"] = "replacement"
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(to: plist)
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/MacOS/fixture"))
        let executable = app.appendingPathComponent("Contents/MacOS/replacement")
        try Data().write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)

        let after = await StartMenuCatalog.scan(directories: [root])
        XCTAssertEqual(after.map(\.bundleID), ["example.replacement"])
        XCTAssertEqual(after.first?.name, "Replacement")
        XCTAssertEqual(after.first?.url.resolvingSymlinksInPath(), app.resolvingSymlinksInPath())
    }

    func testSpotlightNameIsPreservedUntilLocalizedBundleMetadataChanges() async throws {
        let root = try folder()
        let app = try fixture(in: root, name: "Global Name", bundleID: "example.localized")
        let language = Locale.preferredLanguages.first ?? "en"
        let localized = app.appendingPathComponent("Contents/Resources/\(language).lproj", isDirectory: true)
        try FileManager.default.createDirectory(at: localized, withIntermediateDirectories: true)
        let strings = localized.appendingPathComponent("InfoPlist.strings")
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "Localized Name"],
            format: .binary,
            options: 0
        ).write(to: strings)
        let before = await StartMenuCatalog.scan(directories: [root])
        let item = try XCTUnwrap(MDItemCreateWithURL(nil, app as CFURL))
        let spotlightName = try XCTUnwrap(MDItemCopyAttribute(item, kMDItemDisplayName) as? String)
        XCTAssertEqual(before.first?.name, (spotlightName as NSString).deletingPathExtension)
        try PropertyListSerialization.data(
            fromPropertyList: ["CFBundleDisplayName": "Updated Localized Name"],
            format: .binary,
            options: 0
        ).write(to: strings)

        let after = await StartMenuCatalog.scan(directories: [root])
        XCTAssertEqual(after.first?.name, "Updated Localized Name")
    }

    func testIncompleteBundleAppearsWhenExecutableCopyAndPermissionsFinish() async throws {
        let root = try folder()
        let incomplete = try fixture(in: root, name: "Installing", bundleID: "example.installing", executable: false)
        try fixture(in: root, name: "Marker", bundleID: "example.marker")
        let catalog = StartMenuCatalog(directories: [root])
        defer { catalog.stop() }
        let scanned = expectation(description: "Incomplete installation has been scanned")
        let initial = catalog.$applications.filter { $0.contains { $0.bundleID == "example.marker" } }.first().sink {
            _ in scanned.fulfill()
        }
        defer { initial.cancel() }
        catalog.start()
        await fulfillment(of: [scanned], timeout: 5)
        XCTAssertFalse(catalog.applications.contains { $0.bundleID == "example.installing" })
        // 최초 디렉터리 변경의 지연 재검색이 끝난 뒤 내부 실행 파일만 완성.
        try await Task.sleep(nanoseconds: 600_000_000)

        let installed = expectation(description: "Completed installation appears without another root change")
        let completion = catalog.$applications.filter { $0.contains { $0.bundleID == "example.installing" } }.first()
            .sink { _ in installed.fulfill() }
        defer { completion.cancel() }
        let binary = incomplete.appendingPathComponent("Contents/MacOS/fixture")
        try Data().write(to: binary)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binary.path)
        await fulfillment(of: [installed], timeout: 5)
        XCTAssertEqual(catalog.pinnedApplications(["example.installing"]).first?.application?.name, "Installing")
    }

    func testStopPreventsRefreshPublicationAndRestartReadsCurrentFiles() async throws {
        let root = try folder()
        let app = try fixture(in: root, name: "Before Stop", bundleID: "example.stop")
        let catalog = StartMenuCatalog(directories: [root])
        let installed = expectation(description: "Initial scan finishes")
        let initial = catalog.$applications.filter { !$0.isEmpty }.first().sink { _ in installed.fulfill() }
        catalog.start()
        await fulfillment(of: [installed], timeout: 5)
        initial.cancel()
        catalog.stop()
        let unchanged = expectation(description: "Stopped catalog does not publish")
        unchanged.isInverted = true
        let stopped = catalog.$applications.dropFirst().sink { _ in unchanged.fulfill() }
        try FileManager.default.removeItem(at: app)
        catalog.refresh()
        await fulfillment(of: [unchanged], timeout: 0.5)
        stopped.cancel()
        XCTAssertEqual(catalog.applications.map(\.bundleID), ["example.stop"])

        let removed = expectation(description: "Restart reads the current directory")
        let restarted = catalog.$applications.filter(\.isEmpty).first().sink { _ in removed.fulfill() }
        catalog.start()
        defer {
            restarted.cancel()
            catalog.stop()
        }
        await fulfillment(of: [removed], timeout: 5)
    }
}
