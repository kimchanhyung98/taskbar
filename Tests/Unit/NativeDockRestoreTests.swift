import AppKit
import XCTest

@MainActor
final class NativeDockRestoreTests: XCTestCase {
    func testVariantHandoffRecoversOriginalDockBeforeRecordingNewBaseline() async throws {
        for scenario in ["initial", "restart", "resume"] {
            let original: [String: Any] = ["orientation": "left", "tilesize": 52, "autohide-delay": 0.5]
            let dock = DockDomain(original)
            try await dock.service().apply(delay: AppSettingsStore.neverWakeDelay)
            let suite = "NativeDockVariantTests.\(UUID().uuidString)"
            let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let store = AppSettingsStore(defaults: defaults)
            store.setNativeDockRequestedDelay(AppSettingsStore.neverWakeDelay)
            func makeCoordinator() -> SettingsCoordinator {
                SettingsCoordinator(
                    store: store,
                    drawerStore: DrawerStore(defaults: defaults, readDockTiles: { nil }),
                    launchAtLoginService: LaunchServiceStub(state: .off),
                    nativeDockPreferencesService: dock.service(defaults: defaults),
                    updateService: UpdateControlStub(),
                    hotKeyRegistrar: { _ in .registered }
                )
            }
            var coordinator = makeCoordinator()
            if scenario != "initial" {
                dock.failsRestoration = true
                let error = await coordinator.startNativeDockSession(recovering: { [dock.service()] })
                XCTAssertNotNil(error)
                let terminationError = await coordinator.finishNativeDockSession()
                XCTAssertNil(terminationError)
                XCTAssertEqual(dock.values["autohide-delay"] as? Double, AppSettingsStore.neverWakeDelay)
                dock.failsRestoration = false
                if scenario == "restart" { coordinator = makeCoordinator() }
            }
            let startupError =
                if scenario == "resume" {
                    await coordinator.resumeNativeDockSession()
                } else {
                    await coordinator.startNativeDockSession(recovering: { [dock.service()] })
                }
            XCTAssertNil(startupError)
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, AppSettingsStore.neverWakeDelay)
            let terminationError = await coordinator.finishNativeDockSession()
            XCTAssertNil(terminationError)
            XCTAssertEqual(dock.values as NSDictionary, original as NSDictionary)
            let remainingExternalChanges = try await dock.service().restoreAutohidePreferences()
            XCTAssertFalse(remainingExternalChanges)
        }
    }

    func testMinimizeReaderUsesCurrentValuesAndDefaultsWithoutWriting() async {
        let dock = DockDomain()
        let service = dock.service()
        let missing = await service.currentMinimizePreferences()
        XCTAssertEqual(missing, DockMinimizePreferences(effect: .genie, intoApplication: false))
        dock.values = ["mineffect": "scale", "minimize-to-application": NSNumber(value: true)]
        let changed = await service.currentMinimizePreferences()
        XCTAssertEqual(changed, DockMinimizePreferences(effect: .scale, intoApplication: true))
        dock.values["mineffect"] = "unknown"
        let unknown = await service.currentMinimizePreferences()
        XCTAssertEqual(unknown?.effect, .genie)
        XCTAssertEqual(dock.restarts, 0)
        XCTAssertEqual(dock.values["mineffect"] as? String, "unknown")
    }

    func testMinimizeReaderReturnsNilOnReadFailureAndSkipsSandboxReads() async {
        let dock = DockDomain()
        let failed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: false),
            runner: { _, _ in XCTFail("읽기에서 시스템 명령 실행 금지") },
            defaults: UserDefaults(suiteName: dock.suite)!,
            readDockValue: { _ in throw SettingsTestError.failed }
        )
        let failedResult = await failed.currentMinimizePreferences()
        XCTAssertNil(failedResult)
        let sandboxed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            runner: { _, _ in XCTFail("샌드박스에서 시스템 명령 실행 금지") },
            defaults: UserDefaults(suiteName: dock.suite)!,
            readDockValue: { _ in
                XCTFail("샌드박스에서 Dock 읽기 금지")
                return nil
            }
        )
        let sandboxResult = await sandboxed.currentMinimizePreferences()
        XCTAssertNil(sandboxResult)
    }

    func testExternalDockEditAlsoDiscardsAnUncommittedFirstRunHideRequest() async throws {
        let dock = DockDomain(["autohide": false])
        let defaults = try XCTUnwrap(UserDefaults(suiteName: dock.suite))
        let service = dock.service(defaults: defaults)
        try await service.apply(delay: AppSettingsStore.neverWakeDelay)
        dock.values["autohide-delay"] = 2

        let preservedExternalChange = try await service.restoreAutohidePreferences()
        XCTAssertTrue(preservedExternalChange)
        XCTAssertNil(AppSettingsStore(defaults: defaults).nativeDockRequestedDelay)
    }

    private final class DefaultsProbe: UserDefaults {
        enum Event: Equatable {
            case removed(String)
            case set(String)
            case synchronized
        }

        var events: [Event] = []

        override func set(_ value: Any?, forKey defaultName: String) {
            super.set(value, forKey: defaultName)
            events.append(.set(defaultName))
        }

        override func removeObject(forKey defaultName: String) {
            super.removeObject(forKey: defaultName)
            events.append(.removed(defaultName))
        }

        override func synchronize() -> Bool {
            guard super.synchronize() else { return false }
            events.append(.synchronized)
            return true
        }
    }

    /// 실제 Dock 명령을 실행하지 않고 쓰기 전후 실패와 재시작 횟수를 재현.
    // 시스템 작업은 직렬 큐에서 실행하고, 테스트는 작업 완료 후에만 값을 변경.
    private final class DockDomain: @unchecked Sendable {
        let suite = "NativeDockRestoreTests." + UUID().uuidString
        var values: [String: Any]
        var failBefore: String?
        var failAfter: String?
        var failsRestoration = false
        var restarts = 0

        init(_ values: [String: Any] = [:]) {
            self.values = values
        }

        deinit {
            UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
        }

        @MainActor
        func service(defaults: UserDefaults? = nil) -> NativeDockPreferencesService {
            NativeDockPreferencesService(
                sandbox: SandboxEnvironment(isSandboxed: false),
                runner: { try self.run($0, $1) },
                defaults: defaults ?? UserDefaults(suiteName: suite)!,
                readDockValue: { self.values[$0] },
                restoreDockValue: { key, value in
                    if self.failsRestoration { throw SettingsTestError.failed }
                    self.values[key] = value
                }
            )
        }

        private func run(_ executable: String, _ arguments: [String]) throws {
            if executable == "/usr/bin/killall", arguments == ["Dock"] {
                if failBefore == "restart" { throw SettingsTestError.failed }
                restarts += 1
                return
            }
            guard executable == "/usr/bin/defaults", arguments.count == 5,
                arguments[0] == "write", arguments[1] == "com.apple.dock"
            else { throw SettingsTestError.failed }
            let key = arguments[2]
            if failBefore == key { throw SettingsTestError.failed }
            switch arguments[3] {
            case "-bool":
                values[key] = NSNumber(value: try XCTUnwrap(Bool(arguments[4])))
            case "-float":
                values[key] = NSNumber(value: try XCTUnwrap(Float(arguments[4])))
            case "-int":
                values[key] = NSNumber(value: try XCTUnwrap(Int(arguments[4])))
            case "-string":
                values[key] = arguments[4]
            default: throw SettingsTestError.failed
            }
            if failAfter == key { throw SettingsTestError.failed }
        }
    }

    private func assertDockFailure(
        file: StaticString = #filePath,
        line: UInt = #line,
        _ operation: () async throws -> Void
    ) async throws {
        do {
            try await operation()
            XCTFail("주입한 Dock 명령 오류가 전달되어야 함", file: file, line: line)
        } catch SettingsTestError.failed {}
    }

    func testHideToggleRestoresSizePositionDelayAndMagnificationAcrossCycles() async {
        let dock = DockDomain([
            "autohide": true, "autohide-delay": 0.7, "orientation": "left",
            "tilesize": 48, "magnification": true,
        ])
        let defaults = UserDefaults(suiteName: dock.suite)!
        let store = AppSettingsStore(defaults: defaults)
        let coordinator = SettingsCoordinator(
            store: store,
            drawerStore: DrawerStore(defaults: defaults, readDockTiles: { nil }),
            launchAtLoginService: LaunchServiceStub(state: .off),
            nativeDockPreferencesService: dock.service(defaults: defaults),
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered },
            startMenuHotKeyRegistrar: { _ in .registered }
        )
        for _ in 0..<2 {
            let hidden = await coordinator.setNativeDockHidden(true)
            XCTAssertNil(hidden.error)
            XCTAssertEqual(dock.values["tilesize"] as? Int, 1)
            XCTAssertEqual(dock.values["orientation"] as? String, "bottom")
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, 999)
            XCTAssertEqual(dock.values["magnification"] as? Bool, false)

            let restored = await coordinator.setNativeDockHidden(false)
            XCTAssertNil(restored.error)
            XCTAssertEqual(dock.values["autohide"] as? Bool, true)
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, 0.7)
            XCTAssertEqual(dock.values["orientation"] as? String, "left")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 48)
            XCTAssertEqual(dock.values["magnification"] as? Bool, true)
            XCTAssertFalse(store.hidesNativeDock)
        }
        XCTAssertEqual(dock.restarts, 4)

        let moved = await coordinator.applyDockPosition(.right)
        XCTAssertNil(moved)
        XCTAssertEqual(coordinator.dockPosition, .right)
        XCTAssertEqual(dock.values["orientation"] as? String, "right")
        let hiddenAgain = await coordinator.setNativeDockHidden(true)
        XCTAssertNil(hiddenAgain.error)
        let rejected = await coordinator.applyDockPosition(.left)
        XCTAssertNotNil(rejected)
        XCTAssertEqual(dock.values["orientation"] as? String, "bottom")
        let finished = await coordinator.finishNativeDockSession()
        XCTAssertNil(finished)
        XCTAssertEqual(dock.values["orientation"] as? String, "right")
    }

    func testPositionSelectionPersistsWithoutChangingOtherDockPreferences() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": 0.7, "tilesize": 48, "magnification": true])
        let service = dock.service()
        for position in NativeDockPosition.allCases {
            var recommendations = NativeDockRecommendations(
                autoHideDelay: nil,
                minimizeEffectScale: false,
                minimizeIntoAppIcon: false
            )
            recommendations.position = position
            XCTAssertFalse(recommendations.isEmpty)
            try await service.apply(recommendations: recommendations)
            let actual = await service.currentPosition()
            XCTAssertEqual(actual, position)
            _ = try await service.restoreAutohidePreferences()
            XCTAssertEqual(dock.values["orientation"] as? String, position.rawValue)
            XCTAssertEqual(dock.values["autohide"] as? Bool, false)
            XCTAssertEqual(dock.values["autohide-delay"] as? Double, 0.7)
            XCTAssertEqual(dock.values["tilesize"] as? Int, 48)
            XCTAssertEqual(dock.values["magnification"] as? Bool, true)
        }
        XCTAssertEqual(dock.restarts, 3)
    }

    func testPositionAfterFailedHidePersistsWhileOtherDockPreferencesRestore() async {
        let original: [String: Any] = [
            "autohide": false, "autohide-delay": 0.7, "orientation": "left",
            "tilesize": 48, "magnification": true,
        ]
        let dock = DockDomain(original)
        let defaults = UserDefaults(suiteName: dock.suite)!
        let store = AppSettingsStore(defaults: defaults)
        store.setNativeDockRequestedDelay(nil)
        let coordinator = SettingsCoordinator(
            store: store,
            drawerStore: DrawerStore(defaults: defaults, readDockTiles: { nil }),
            launchAtLoginService: LaunchServiceStub(state: .off),
            nativeDockPreferencesService: dock.service(defaults: defaults),
            updateService: UpdateControlStub(),
            hotKeyRegistrar: { _ in .registered }
        )
        dock.failBefore = "restart"
        let hidden = await coordinator.setNativeDockHidden(true)
        XCTAssertNotNil(hidden.error)
        XCTAssertFalse(store.hidesNativeDock)
        dock.failBefore = nil
        for position in [NativeDockPosition.right, .bottom] {
            let error = await coordinator.applyDockPosition(position)
            XCTAssertNil(error)
            XCTAssertEqual(coordinator.dockPosition, position)
        }
        let error = await coordinator.finishNativeDockSession()
        XCTAssertNil(error)
        var expected = original
        expected["orientation"] = "bottom"
        XCTAssertEqual(dock.values as NSDictionary, expected as NSDictionary)
    }

    func testPositionFailureKeepsRecoverablePreferencesBeforeAndAfterItsWrite() async throws {
        for failure in ["restore", "beforeWrite", "afterWrite"] {
            let original: [String: Any] = [
                "autohide": false, "autohide-delay": 0.7, "orientation": "left",
                "tilesize": 48, "magnification": true,
            ]
            let dock = DockDomain(original)
            dock.failBefore = "restart"
            try await assertDockFailure { try await dock.service().apply(delay: AppSettingsStore.neverWakeDelay) }
            dock.failBefore = failure == "beforeWrite" ? "orientation" : nil
            dock.failAfter = failure == "afterWrite" ? "orientation" : nil
            dock.failsRestoration = failure == "restore"
            var position = NativeDockRecommendations(
                autoHideDelay: nil,
                minimizeEffectScale: false,
                minimizeIntoAppIcon: false
            )
            position.position = .right
            try await assertDockFailure { try await dock.service().apply(recommendations: position) }
            XCTAssertEqual(
                dock.values["orientation"] as? String,
                failure == "restore" ? "bottom" : failure == "beforeWrite" ? "left" : "right"
            )
            dock.failBefore = nil
            dock.failAfter = nil
            dock.failsRestoration = false
            if failure == "restore" { try await dock.service().apply(recommendations: position) }
            _ = try await dock.service().restoreAutohidePreferences()
            var expected = original
            if failure != "beforeWrite" { expected["orientation"] = "right" }
            XCTAssertEqual(dock.values as NSDictionary, expected as NSDictionary)
        }
    }

    func testPositionReaderHandlesMissingInvalidAndUnreadablePreferences() async {
        let dock = DockDomain()
        let service = dock.service()
        let missing = await service.currentPosition()
        XCTAssertEqual(missing, .bottom)
        for value in ["unknown", 42] as [Any] {
            dock.values["orientation"] = value
            let invalid = await service.currentPosition()
            XCTAssertNil(invalid)
        }
        let unreadable = NativeDockPreferencesService(
            readDockValue: { _ in throw SettingsTestError.failed }
        )
        let failed = await unreadable.currentPosition()
        XCTAssertNil(failed)
        let sandboxed = NativeDockPreferencesService(
            sandbox: SandboxEnvironment(isSandboxed: true),
            readDockValue: { _ in
                XCTFail("샌드박스에서 Dock 읽기 금지")
                return "left"
            }
        )
        let blocked = await sandboxed.currentPosition()
        XCTAssertNil(blocked)
    }

    func testRepeatedApplicationsRestoreOriginalValuesAndPlistTypesAcrossRelaunch() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": NSNumber(value: 3)])
        try await dock.service().apply(delay: 0.3)
        try await dock.service().apply(delay: 0.7)
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        let enabled = try XCTUnwrap(dock.values["autohide"] as? NSNumber)
        let delay = try XCTUnwrap(dock.values["autohide-delay"] as? NSNumber)
        XCTAssertEqual(CFGetTypeID(enabled), CFBooleanGetTypeID())
        XCTAssertFalse(enabled.boolValue)
        XCTAssertEqual(CFGetTypeID(delay), CFNumberGetTypeID())
        XCTAssertFalse(CFNumberIsFloatType(delay))
        XCTAssertEqual(delay.intValue, 3)
    }

    func testRestoreRemovesInitiallyAbsentKeysAndKeepsOtherDockPreferences() async throws {
        let dock = DockDomain(["orientation": "left", "mineffect": "genie"])
        try await dock.service().apply(
            recommendations: NativeDockRecommendations(
                autoHideDelay: 0.3,
                minimizeEffectScale: true,
                minimizeIntoAppIcon: true
            )
        )
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertNil(dock.values["autohide"])
        XCTAssertNil(dock.values["autohide-delay"])
        XCTAssertEqual(dock.values["mineffect"] as? String, "scale")
        XCTAssertEqual(dock.values["minimize-to-application"] as? Bool, true)
        XCTAssertEqual(dock.values["orientation"] as? String, "left")
    }

    func testNeverWakeReplacesAndRestoresAppearanceAcrossModeChangesAndQuit() async throws {
        for nextDelay in [0.5, AppSettingsStore.neverHideDelay] {
            let dock = DockDomain(["orientation": "left", "tilesize": 52])
            let service = dock.service()
            try await service.apply(delay: AppSettingsStore.neverWakeDelay)
            XCTAssertEqual(dock.values["orientation"] as? String, "bottom")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 1)
            XCTAssertEqual(dock.values["magnification"] as? Bool, false)
            dock.values["tilesize"] = 42
            try await service.apply(delay: nextDelay)
            XCTAssertEqual(dock.values["orientation"] as? String, "left")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 42)
            XCTAssertNil(dock.values["magnification"])
            try await service.apply(delay: AppSettingsStore.neverWakeDelay)
            let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
            XCTAssertFalse(preservedExternalChange)
            XCTAssertEqual(dock.values["orientation"] as? String, "left")
            XCTAssertEqual(dock.values["tilesize"] as? Int, 42)
            XCTAssertNil(dock.values["magnification"])
            XCTAssertEqual(dock.restarts, 4)
        }
    }

    func testPartialCompactDockWriteRecoversAfterRelaunch() async throws {
        let dock = DockDomain(["orientation": "right", "magnification": true])
        dock.failAfter = "tilesize"
        try await assertDockFailure { try await dock.service().apply(delay: AppSettingsStore.neverWakeDelay) }
        dock.failAfter = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.values["orientation"] as? String, "right")
        XCTAssertNil(dock.values["tilesize"])
        XCTAssertEqual(dock.values["magnification"] as? Bool, true)
        XCTAssertNil(dock.values["autohide-delay"])
    }

    func testRestorePreservesOnlyTheExternallyChangedKey() async throws {
        let externalDelay = DockDomain(["autohide": false])
        try await externalDelay.service().apply(delay: 0.3)
        externalDelay.values["autohide-delay"] = 4
        let preservedDelay = try await externalDelay.service().restoreAutohidePreferences()
        XCTAssertTrue(preservedDelay)
        XCTAssertEqual(externalDelay.values["autohide-delay"] as? Int, 4)
        XCTAssertEqual(externalDelay.values["autohide"] as? Bool, false)

        let externalAutohide = DockDomain(["autohide-delay": 3])
        try await externalAutohide.service().apply(delay: 0.3)
        externalAutohide.values["autohide"] = false
        let preservedAutohide = try await externalAutohide.service().restoreAutohidePreferences()
        XCTAssertTrue(preservedAutohide)
        XCTAssertEqual(externalAutohide.values["autohide"] as? Bool, false)
        XCTAssertEqual(externalAutohide.values["autohide-delay"] as? Int, 3)
    }

    func testApplyAfterExternalEditUsesTheNewValueAsTheRestoreBaseline() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": 1])
        try await dock.service().apply(delay: 0.3)
        dock.values["autohide-delay"] = 4
        try await dock.service().apply(delay: 0.6)
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 4)
    }

    func testFailedSecondWriteRestoresTheBaselineAfterRelaunchWhetherOrNotItLanded() async throws {
        for writeLanded in [false, true] {
            let dock = DockDomain(["autohide": false, "autohide-delay": 3])
            try await dock.service().apply(delay: 0.3)
            if writeLanded {
                dock.failAfter = "autohide-delay"
            } else {
                dock.failBefore = "autohide-delay"
            }
            try await assertDockFailure { try await dock.service().apply(delay: 0.7) }
            XCTAssertEqual(dock.values["autohide-delay"] as? Float, writeLanded ? 0.7 : 0.3)
            dock.failBefore = nil
            dock.failAfter = nil
            let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
            XCTAssertFalse(preservedExternalChange)
            XCTAssertEqual(dock.values["autohide"] as? Bool, false)
            XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
        }
    }

    func testFirstPartialApplicationRestoresTheOnlyWriteThatLanded() async throws {
        let dock = DockDomain(["autohide-delay": 3])
        dock.failBefore = "autohide-delay"
        try await assertDockFailure { try await dock.service().apply(delay: 0.3) }
        XCTAssertEqual(dock.values["autohide"] as? Bool, true)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
        dock.failBefore = nil
        _ = try await dock.service().restoreAutohidePreferences()
        XCTAssertNil(dock.values["autohide"])
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
    }

    func testFailedRestoreRestartIsRetriedAfterRelaunch() async throws {
        let dock = DockDomain(["autohide": false])
        try await dock.service().apply(delay: 0.3)
        dock.failBefore = "restart"
        try await assertDockFailure { _ = try await dock.service().restoreAutohidePreferences() }
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertNil(dock.values["autohide-delay"])
        dock.failBefore = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.restarts, 2)
        _ = try await dock.service().restoreAutohidePreferences()
        XCTAssertEqual(dock.restarts, 2)
    }

    func testRestoreRetryLeavesRelinquishedKeyAloneEvenIfItsValueMatchesOurWriteAgain() async throws {
        let dock = DockDomain(["autohide-delay": 3])
        try await dock.service().apply(delay: 0.3)
        dock.values["autohide"] = false
        dock.failBefore = "restart"
        try await assertDockFailure { _ = try await dock.service().restoreAutohidePreferences() }
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)

        dock.values["autohide"] = true
        dock.failBefore = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertTrue(preservedExternalChange)
        XCTAssertEqual(dock.values["autohide"] as? Bool, true)
        XCTAssertEqual(dock.restarts, 2)
    }

    func testRelaunchRestoresBothWritesAfterApplyRestartFails() async throws {
        let dock = DockDomain(["autohide": false, "autohide-delay": 3])
        dock.failBefore = "restart"
        try await assertDockFailure { try await dock.service().apply(delay: 0.3) }
        XCTAssertEqual(dock.values["autohide"] as? Bool, true)
        XCTAssertEqual(dock.values["autohide-delay"] as? Float, 0.3)
        XCTAssertEqual(dock.restarts, 0)

        dock.failBefore = nil
        let preservedExternalChange = try await dock.service().restoreAutohidePreferences()
        XCTAssertFalse(preservedExternalChange)
        XCTAssertEqual(dock.values["autohide"] as? Bool, false)
        XCTAssertEqual(dock.values["autohide-delay"] as? Int, 3)
        XCTAssertEqual(dock.restarts, 1)
    }

    func testOnlyExternalEditDisablesAndSynchronizesDockHidingBeforeRemovingTheRestoreJournal() async throws {
        let requestKey = AppSettingsStore.requestedNativeDockDelayKey
        let journalKey = TaskbarIdentity.releaseID + ".autoHide.nativeDock.restoreJournal"
        for externalEdit in [false, true] {
            let dock = DockDomain(["autohide": false])
            let defaults = try XCTUnwrap(DefaultsProbe(suiteName: dock.suite))
            defaults.set(0.3, forKey: requestKey)
            let service = dock.service(defaults: defaults)
            try await service.apply(delay: 0.3)
            if externalEdit { dock.values["autohide-delay"] = 2 }
            defaults.events = []

            let preservedExternalChange = try await service.restoreAutohidePreferences()
            XCTAssertEqual(preservedExternalChange, externalEdit)
            let journalRemoval = try XCTUnwrap(defaults.events.firstIndex(of: .removed(journalKey)))
            if externalEdit {
                let requestRemoval = try XCTUnwrap(defaults.events.firstIndex(of: .set(requestKey)))
                let firstSyncAfterRemoval = try XCTUnwrap(
                    defaults.events.indices.first {
                        $0 > requestRemoval && defaults.events[$0] == .synchronized
                    }
                )
                XCTAssertLessThan(firstSyncAfterRemoval, journalRemoval)
                XCTAssertEqual(defaults.double(forKey: requestKey), AppSettingsStore.neverHideDelay)
            } else {
                XCTAssertFalse(defaults.events.contains(.removed(requestKey)))
                XCTAssertEqual(defaults.object(forKey: requestKey) as? Double, 0.3)
            }
        }
    }

}
