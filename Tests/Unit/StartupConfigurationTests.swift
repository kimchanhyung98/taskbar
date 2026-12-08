import XCTest

@testable import Taskbar

@MainActor
final class StartupConfigurationTests: XCTestCase {
    private func withFixture(_ body: (URL, UserDefaults, String) throws -> Void) throws {
        let suite = "StartupConfigurationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
        try body(directory.appendingPathComponent("settings.json"), defaults, suite)
    }

    private func configuration(theme: TaskbarTheme = .windows10) throws -> TaskbarConfiguration {
        let suite = "StartupConfigurationTests.Source." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults, persistentDomainName: suite)
        store.applyThemeDefaults(theme)
        store.setRecordsAppUsage(false)
        store.setStartMenuPreferences(StartMenuPreferences(locked: true, listFraction: 0.6))
        defaults.set(["ja"], forKey: "AppleLanguages")
        return TaskbarConfiguration(store: store, startPins: ["com.apple.Music"], taskbarPins: [])
    }

    private func apply(_ url: URL, _ defaults: UserDefaults, _ suite: String) throws -> StartupConfiguration.Outcome {
        try StartupConfiguration.applyIfChanged(
            url: url,
            defaults: defaults,
            persistentDomainName: suite,
            canApply: { true }
        )
    }

    func testMissingFileDoesNotCreatePreferencesOrChangeInstallLineage() throws {
        try withFixture { url, defaults, suite in
            XCTAssertEqual(try apply(url, defaults, suite), .missing)
            XCTAssertEqual(InstallLineage.capture(defaults: defaults, bundleID: suite), .pristine)
            XCTAssertNil(defaults.string(forKey: StartupConfiguration.fingerprintKey))
        }
    }

    func testFreshInstallUsesFileBeforeStoresAndDoesNotReseedEmptyPins() throws {
        let value = try configuration()
        try withFixture { url, defaults, suite in
            try value.encoded().write(to: url)
            XCTAssertEqual(try apply(url, defaults, suite), .applied)
            let store = AppSettingsStore(defaults: defaults, persistentDomainName: suite)
            let start = DrawerStore(
                defaults: defaults,
                readDockTiles: {
                    XCTFail("고정 앱을 다시 가져오면 안 됨")
                    return nil
                }
            )
            let kept = KeptAppStore(defaults: defaults)
            XCTAssertEqual(
                TaskbarConfiguration(store: store, startPins: start.bundleIDs, taskbarPins: kept.bundleIDs),
                value
            )
            XCTAssertEqual(InstallLineage.capture(defaults: defaults, bundleID: suite), .priorUse)
            XCTAssertTrue(store.hasSeenWelcome)
            XCTAssertFalse(store.isFirstRunThemePending)
            XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["ja"])
            XCTAssertEqual(defaults.string(forKey: StartupConfiguration.fingerprintKey)?.count, 64)
        }
    }

    func testUnchangedFilePreservesEditsAndAtomicReplacementAppliesChangedContents() throws {
        let value = try configuration()
        let replacement = try configuration(theme: .windows11)
        try withFixture { url, defaults, suite in
            try value.encoded().write(to: url)
            XCTAssertEqual(try apply(url, defaults, suite), .applied)
            let fingerprint = defaults.string(forKey: StartupConfiguration.fingerprintKey)
            let store = AppSettingsStore(defaults: defaults, persistentDomainName: suite)
            store.setStartIcon("apple")
            store.setRecordsAppUsage(true)
            DrawerStore(defaults: defaults, readDockTiles: { nil }).replace(with: [])
            XCTAssertEqual(try apply(url, defaults, suite), .unchanged)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).startIcon, "apple")
            XCTAssertTrue(AppSettingsStore(defaults: defaults).recordsAppUsage)
            XCTAssertEqual(DrawerStore(defaults: defaults, readDockTiles: { nil }).bundleIDs, [])
            XCTAssertEqual(defaults.string(forKey: StartupConfiguration.fingerprintKey), fingerprint)
            try replacement.encoded().write(to: url, options: .atomic)
            XCTAssertEqual(try apply(url, defaults, suite), .applied)
            XCTAssertEqual(AppSettingsStore(defaults: defaults).theme, .windows11)
            XCTAssertEqual(
                DrawerStore(defaults: defaults, readDockTiles: { nil }).bundleIDs,
                replacement.pinnedStartApps
            )
            XCTAssertNotEqual(defaults.string(forKey: StartupConfiguration.fingerprintKey), fingerprint)
        }
    }

    func testInvalidFileDoesNotPartiallyApplyOrAdvanceFingerprintAndCanBeRetried() throws {
        let value = try configuration()
        try withFixture { url, defaults, suite in
            try value.encoded().write(to: url)
            _ = try apply(url, defaults, suite)
            let before = defaults.persistentDomain(forName: suite)! as NSDictionary
            var unsupported = value
            unsupported.version = 999
            let invalidFiles = [
                Data("{".utf8), try JSONEncoder().encode(unsupported),
                Data(repeating: 32, count: TaskbarConfiguration.maximumBytes + 1),
            ]
            for data in invalidFiles {
                try data.write(to: url, options: .atomic)
                XCTAssertThrowsError(try apply(url, defaults, suite))
                XCTAssertEqual(defaults.persistentDomain(forName: suite)! as NSDictionary, before)
            }
            try configuration(theme: .windows11).encoded().write(to: url, options: .atomic)
            XCTAssertEqual(try apply(url, defaults, suite), .applied)
        }
    }

    func testDeferredApplicationKeepsDomainPristineUntilNextLaunch() throws {
        let value = try configuration()
        try withFixture { url, defaults, suite in
            try value.encoded().write(to: url)
            XCTAssertEqual(
                try StartupConfiguration.applyIfChanged(
                    url: url,
                    defaults: defaults,
                    persistentDomainName: suite,
                    canApply: { false }
                ),
                .deferred
            )
            XCTAssertEqual(InstallLineage.capture(defaults: defaults, bundleID: suite), .pristine)
            XCTAssertEqual(try apply(url, defaults, suite), .applied)
        }
    }

    func testSymlinkIsReadOnlyAndRemovingFileKeepsAppliedSettingsAndFingerprint() throws {
        let data = try configuration().encoded()
        try withFixture { url, defaults, suite in
            let source = url.deletingLastPathComponent().appendingPathComponent("source.json")
            try data.write(to: source)
            let modified = try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: source)
            XCTAssertEqual(try apply(url, defaults, suite), .applied)
            XCTAssertEqual(try Data(contentsOf: source), data)
            XCTAssertEqual(
                try source.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                modified
            )
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: url.path), source.path)
            let before = defaults.persistentDomain(forName: suite)! as NSDictionary
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(try apply(url, defaults, suite), .missing)
            XCTAssertEqual(defaults.persistentDomain(forName: suite)! as NSDictionary, before)
            try data.write(to: url)
            XCTAssertEqual(try apply(url, defaults, suite), .unchanged)
        }
    }

    func testNonRegularFilesAreRejectedWithoutWaitingForData() throws {
        try withFixture { url, defaults, suite in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            XCTAssertThrowsError(try apply(url, defaults, suite))
            try FileManager.default.removeItem(at: url)
            XCTAssertEqual(mkfifo(url.path, 0o600), 0)
            XCTAssertThrowsError(try apply(url, defaults, suite))
            XCTAssertEqual(InstallLineage.capture(defaults: defaults, bundleID: suite), .pristine)
        }
    }

    func testIndependentDomainsEachApplyFileAndKeepHistoryAndSystemSettings() throws {
        let value = try configuration()
        try withFixture { url, first, firstSuite in
            try value.encoded().write(to: url)
            try withFixture { _, second, secondSuite in
                let store = AppSettingsStore(defaults: second)
                store.setLaunchAtLogin(true)
                store.setNativeDockAutoHideDelay(2)
                second.set(["existing"], forKey: "startMenuRecentBundleIDs")
                XCTAssertEqual(try apply(url, first, firstSuite), .applied)
                XCTAssertEqual(try apply(url, second, secondSuite), .applied)
                let restored = AppSettingsStore(defaults: second)
                XCTAssertTrue(restored.launchAtLogin)
                XCTAssertEqual(restored.nativeDockAutoHideDelay, 2)
                XCTAssertEqual(second.stringArray(forKey: "startMenuRecentBundleIDs"), ["existing"])
            }
        }
    }

    func testLaunchPreparationProtectsFileSettingsFromDebugResetAndExposesErrors() {
        defer { StartupConfiguration.prepareForLaunch(apply: { .missing }) }
        for outcome in [StartupConfiguration.Outcome.applied, .unchanged, .deferred] {
            StartupConfiguration.prepareForLaunch(apply: { outcome })
            XCTAssertTrue(StartupConfiguration.preservesSettingsOnDebugReset)
            XCTAssertNil(StartupConfiguration.launchError)
        }
        StartupConfiguration.prepareForLaunch(apply: { throw ConfigurationError.invalid })
        XCTAssertTrue(StartupConfiguration.preservesSettingsOnDebugReset)
        XCTAssertNotNil(StartupConfiguration.launchError)
        StartupConfiguration.prepareForLaunch(apply: { .missing })
        XCTAssertFalse(StartupConfiguration.preservesSettingsOnDebugReset)
        XCTAssertNil(StartupConfiguration.launchError)
    }
}
