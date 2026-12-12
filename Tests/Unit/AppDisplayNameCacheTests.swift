import CoreServices
import XCTest

@testable import Taskbar

final class AppDisplayNameCacheTests: XCTestCase {
    func testSuccessfulResolutionIsCached() {
        let cache = AppDisplayNameCache()
        var loads = 0

        XCTAssertEqual(
            cache.value(for: "com.example.app") {
                loads += 1
                return "Example"
            },
            "Example"
        )
        XCTAssertEqual(
            cache.value(for: "com.example.app") {
                loads += 1
                return "Changed"
            },
            "Example"
        )
        XCTAssertEqual(loads, 1)
    }

    func testFailedResolutionIsNotCached() {
        let cache = AppDisplayNameCache()
        var loads = 0

        XCTAssertEqual(
            cache.value(for: "com.example.app") {
                loads += 1
                return nil
            },
            "com.example.app"
        )
        XCTAssertEqual(
            cache.value(for: "com.example.app") {
                loads += 1
                return "Example"
            },
            "Example"
        )
        XCTAssertEqual(loads, 2)
    }

    func testInvalidationOnlyClearsTheNamedBundle() {
        let cache = AppDisplayNameCache()
        _ = cache.value(for: "com.example.a") { "A" }
        _ = cache.value(for: "com.example.b") { "B" }
        cache.invalidate(bundleID: "com.example.a")

        XCTAssertEqual(cache.value(for: "com.example.a") { "A2" }, "A2")
        XCTAssertEqual(cache.value(for: "com.example.b") { "B2" }, "B")
    }

    func testInstalledDisplayNameReadsChangedMetadataFromDisk() throws {
        let url = try makeBundle(name: "Before")
        XCTAssertEqual(Bundle(url: url)?.infoDictionary?["CFBundleName"] as? String, "Before")

        try writeInfo(at: url, name: "After")

        XCTAssertEqual(AppDisplayNameCache.installedDisplayName(at: url), "After")
    }

    func testInstalledDisplayNameReadsChangedLocalizedStringsFromDisk() throws {
        let url = try makeBundle(name: "Base", localized: "Local Before")
        XCTAssertEqual(Bundle(url: url)?.localizedInfoDictionary?["CFBundleName"] as? String, "Local Before")

        try writePlist(
            ["CFBundleName": "Local After"],
            to: url.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings")
        )

        XCTAssertEqual(AppDisplayNameCache.installedDisplayName(at: url), "Local After")
    }

    func testInstalledDisplayNamePreservesLoctableFallback() throws {
        let url = try makeBundle(name: "Base", localized: "Table Name", usesLoctable: true)

        XCTAssertEqual(displayNameWithoutSpotlight(at: url), "Table Name")
    }

    func testInstalledDisplayNameReadsResourceRootStringsFromDisk() throws {
        let url = try makeBundle(name: "Base")
        let strings = url.appendingPathComponent("Contents/Resources/InfoPlist.strings")
        try writePlist(["CFBundleName": "Resource Name"], to: strings)
        XCTAssertEqual(Bundle(url: url)?.localizedInfoDictionary?["CFBundleName"] as? String, "Resource Name")
        XCTAssertEqual(displayNameWithoutSpotlight(at: url), "Resource Name")

        try writePlist(["CFBundleName": "Updated Resource Name"], to: strings)

        XCTAssertEqual(AppDisplayNameCache.installedDisplayName(at: url), "Updated Resource Name")
        try FileManager.default.removeItem(at: strings)
        XCTAssertEqual(AppDisplayNameCache.installedDisplayName(at: url), "Base")
    }

    func testInstalledDisplayNamePrefersLocalizedDirectoryOverResourceRoot() throws {
        let url = try makeBundle(name: "Base", localized: "Localized Name")
        try writePlist(
            ["CFBundleName": "Resource Name"],
            to: url.appendingPathComponent("Contents/Resources/InfoPlist.strings")
        )

        XCTAssertEqual(displayNameWithoutSpotlight(at: url), "Localized Name")
    }

    func testInstalledDisplayNameKeepsSpotlightPriorityForUnchangedMetadata() throws {
        let url = try makeBundle(name: "Base", localized: "Local")
        XCTAssertEqual(Bundle(url: url)?.localizedInfoDictionary?["CFBundleName"] as? String, "Local")
        let item = try XCTUnwrap(MDItemCreateWithURL(nil, url as CFURL))
        let spotlightName = try XCTUnwrap(MDItemCopyAttribute(item, kMDItemDisplayName) as? String)

        XCTAssertEqual(
            AppDisplayNameCache.installedDisplayName(at: url),
            (spotlightName as NSString).deletingPathExtension
        )
    }

    func testInstalledDisplayNameReadsNewLocalizedStringsAfterAnEmptyCache() throws {
        let url = try makeBundle(name: "Base")
        XCTAssertNil(Bundle(url: url)?.localizedInfoDictionary)
        try writePlist(
            ["CFBundleName": "New Local"],
            to: url.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings")
        )

        XCTAssertEqual(AppDisplayNameCache.installedDisplayName(at: url), "New Local")
    }

    func testInstalledDisplayNameDoesNotReuseDeletedLocalizedStrings() throws {
        let url = try makeBundle(name: "Base", localized: "Old Local")
        XCTAssertEqual(Bundle(url: url)?.localizedInfoDictionary?["CFBundleName"] as? String, "Old Local")
        try FileManager.default.removeItem(
            at: url.appendingPathComponent("Contents/Resources/en.lproj/InfoPlist.strings")
        )

        XCTAssertEqual(AppDisplayNameCache.installedDisplayName(at: url), "Base")
    }

    func testInstalledDisplayNameSanitizesNamesAndFallsBackToFilename() throws {
        let url = try makeBundle(name: " Example.app \n")
        XCTAssertEqual(displayNameWithoutSpotlight(at: url), "Example")

        try writeInfo(at: url, name: " \n")

        XCTAssertEqual(displayNameWithoutSpotlight(at: url), url.deletingPathExtension().lastPathComponent)
    }

    @MainActor
    func testActivatedAppDiscardsOnlyItsPlaceholderIconAndBitmap() throws {
        let bundleID = "test.taskbar.missing." + UUID().uuidString
        let otherID = "test.taskbar.other." + UUID().uuidString
        let url = try makeBundle(name: "Installed")
        let installed = AppIconResolver.icon(for: bundleID, at: url)
        let other = AppIconResolver.icon(for: otherID)
        let placeholder = AppIconResolver.icon(for: bundleID)
        let render = {
            AppIconResolver.icon(for: bundleID, points: 24, displayScale: 2, colorScheme: .light, allowsRendering: true)
        }
        let bitmap = render()
        XCTAssertTrue(bitmap === render())
        let revision = AppIconRevision.shared.revision

        AppIconResolver.invalidatePlaceholder(for: bundleID)

        XCTAssertEqual(AppIconRevision.shared.revision, revision + 1)
        XCTAssertTrue(installed === AppIconResolver.icon(for: bundleID, at: url))
        XCTAssertTrue(other === AppIconResolver.icon(for: otherID))
        XCTAssertFalse(placeholder === AppIconResolver.icon(for: bundleID))
        XCTAssertFalse(bitmap === render())
    }

    @MainActor
    func testActivatedPlaceholderRefreshesAfterOriginalIconCacheFills() {
        let bundleID = "test.taskbar.missing." + UUID().uuidString
        let render = {
            AppIconResolver.icon(for: bundleID, points: 24, displayScale: 2, colorScheme: .light, allowsRendering: true)
        }
        let bitmap = render()
        for index in 0..<512 {
            _ = AppIconResolver.icon(for: "\(bundleID).\(index)")
        }
        XCTAssertTrue(bitmap === render())
        let revision = AppIconRevision.shared.revision

        AppIconResolver.invalidatePlaceholder(for: bundleID)

        XCTAssertEqual(AppIconRevision.shared.revision, revision + 1)
        XCTAssertFalse(bitmap === render())
    }

    @MainActor
    func testExplicitPathsKeepSeparateIconCachesForTheSameBundleID() throws {
        let firstURL = try makeBundle(name: "First")
        let secondURL = try makeBundle(name: "Second")
        let bundleID = "test.taskbar.icon." + UUID().uuidString
        let first = AppIconResolver.icon(for: bundleID, at: firstURL)
        let second = AppIconResolver.icon(for: bundleID, at: secondURL)

        XCTAssertFalse(first === second)
        XCTAssertTrue(first === AppIconResolver.icon(for: bundleID, at: firstURL))
        XCTAssertTrue(second === AppIconResolver.icon(for: bundleID, at: secondURL))
    }

    private func makeBundle(name: String, localized: String? = nil, usesLoctable: Bool = false) throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("taskbar-name-test-" + UUID().uuidString + ".app")
        let resources = url.appendingPathComponent("Contents/Resources/en.lproj")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        try writeInfo(at: url, name: name)
        if let localized {
            if usesLoctable {
                try writePlist(
                    ["en": ["CFBundleName": localized], "en~mac": ["CFBundleName": localized]],
                    to: url.appendingPathComponent("Contents/Resources/InfoPlist.loctable")
                )
            } else {
                try writePlist(["CFBundleName": localized], to: resources.appendingPathComponent("InfoPlist.strings"))
            }
        }
        return url
    }

    private func writeInfo(at url: URL, name: String) throws {
        try writePlist(
            [
                "CFBundleIdentifier": "test.taskbar." + url.deletingPathExtension().lastPathComponent,
                "CFBundleName": name,
                "CFBundlePackageType": "APPL",
                "CFBundleDevelopmentRegion": "en",
                "CFBundleLocalizations": ["en"],
            ],
            to: url.appendingPathComponent("Contents/Info.plist")
        )
    }

    private func writePlist(_ value: [String: Any], to url: URL) throws {
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        try data.write(to: url)
    }

    private func displayNameWithoutSpotlight(at url: URL) -> String? {
        AppDisplayNameCache.installedDisplayName(
            at: url,
            info: CFBundleCopyInfoDictionaryInDirectory(url as CFURL) as? [String: Any],
            spotlightItem: nil
        )
    }
}
