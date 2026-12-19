import AppKit
import ImageIO
import XCTest

@MainActor
final class TaskbarConfigurationTests: XCTestCase {
    private func withStore(_ body: (AppSettingsStore, UserDefaults) throws -> Void) throws {
        let suite = "TaskbarConfigurationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        try body(AppSettingsStore(defaults: defaults, persistentDomainName: suite), defaults)
    }

    func testManualPinsRemainExportableAtCapacityAndAllowRemoval() throws {
        try withStore { store, defaults in
            let drawer = DrawerStore(defaults: defaults, readDockTiles: { [] })
            let kept = KeptAppStore(defaults: defaults)
            let ids = (0..<200).map { "app.\($0)" }
            drawer.replace(with: ids)
            kept.replace(with: ids)
            XCTAssertFalse(drawer.canAdd("extra"))
            XCTAssertFalse(kept.canKeep("extra"))
            XCTAssertTrue(kept.canKeep(ids[0]))
            drawer.add("extra")
            kept.add("extra")
            XCTAssertEqual(drawer.bundleIDs, ids)
            XCTAssertEqual(kept.bundleIDs, ids)
            drawer.remove(ids[0])
            kept.toggle(ids[0])
            for id in ["bad id", String(repeating: "x", count: 256), "extra"] {
                drawer.add(id)
                kept.add(id)
            }
            let expected = Array(ids.dropFirst()) + ["extra"]
            XCTAssertEqual(drawer.bundleIDs, expected)
            XCTAssertEqual(kept.bundleIDs, expected)
            let config = TaskbarConfiguration(store: store, startPins: drawer.bundleIDs, taskbarPins: kept.bundleIDs)
            XCTAssertEqual(try TaskbarConfiguration.decode(config.encoded()), config)
        }
    }

    func testOversizedSavedListsKeepTheFirst200InDisplayOrderAndBackUpTheOriginals() throws {
        try withStore { store, defaults in
            let ids = (0..<1001).map { "app.\($0)" }
            let startOrder = Array(ids.prefix(201).reversed())
            defaults.set(ids, forKey: KeptAppStore.defaultsKey)
            defaults.set(Array(startOrder.reversed()), forKey: "drawerBundleIDs")
            defaults.set(startOrder, forKey: "drawerDisplayOrder")
            let kept = KeptAppStore(defaults: defaults)
            let drawer = DrawerStore(defaults: defaults, readDockTiles: { nil })
            XCTAssertEqual(kept.bundleIDs, Array(ids.prefix(200)))
            XCTAssertEqual(drawer.bundleIDs, Array(startOrder.prefix(200)))
            let config = TaskbarConfiguration(store: store, startPins: drawer.bundleIDs, taskbarPins: kept.bundleIDs)
            XCTAssertEqual(try TaskbarConfiguration.decode(config.encoded()), config)
            kept.remove(ids[0])
            drawer.remove(startOrder[0])
            XCTAssertEqual(KeptAppStore(defaults: defaults).bundleIDs, kept.bundleIDs)
            XCTAssertEqual(DrawerStore(defaults: defaults).bundleIDs, drawer.bundleIDs)
            XCTAssertEqual(defaults.stringArray(forKey: KeptAppStore.defaultsKey + ".before200Limit"), ids)
            XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs.before200Limit"), startOrder)
        }
    }

    func testInvalidLegacyPinsAreBackedUpAndDoNotPreventExport() throws {
        try withStore { store, defaults in
            let ids = ["first", "bad id", String(repeating: "x", count: 256), "last"]
            defaults.set(ids, forKey: KeptAppStore.defaultsKey)
            defaults.set(true, forKey: KeptAppStore.finderSeedKey)
            defaults.set(ids, forKey: "drawerBundleIDs")
            let kept = KeptAppStore(defaults: defaults)
            let drawer = DrawerStore(defaults: defaults, readDockTiles: { nil })
            XCTAssertEqual(kept.bundleIDs, ["first", "last"])
            XCTAssertEqual(drawer.bundleIDs, ["first", "last"])
            for key in [KeptAppStore.defaultsKey, "drawerBundleIDs"] {
                XCTAssertEqual(defaults.stringArray(forKey: key), ["first", "last"])
                XCTAssertEqual(defaults.stringArray(forKey: key + ".before200Limit"), ids)
            }
            let config = TaskbarConfiguration(store: store, startPins: drawer.bundleIDs, taskbarPins: kept.bundleIDs)
            XCTAssertEqual(try TaskbarConfiguration.decode(config.encoded()), config)
        }
    }

    func testImportRejects201PinsInEitherListWithoutApplyingTheOtherList() throws {
        try withStore { store, defaults in
            let ids = (0..<201).map { "app.\($0)" }
            let valid = TaskbarConfiguration(store: store, startPins: ["start"], taskbarPins: ["task"])
            let data = try valid.encoded()
            for key in ["pinnedStartApps", "pinnedTaskbarApps"] {
                var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
                json[key] = ids
                let invalid = try JSONSerialization.data(withJSONObject: json)
                XCTAssertThrowsError(try TaskbarConfiguration.decode(invalid))
                let raw = try JSONDecoder().decode(TaskbarConfiguration.self, from: invalid)
                XCTAssertThrowsError(try raw.applyWhileStopped(defaults: defaults))
            }
            XCTAssertNil(defaults.object(forKey: KeptAppStore.defaultsKey))
            XCTAssertNil(defaults.object(forKey: "drawerBundleIDs"))
        }
    }

    func testDrawerDockImportChecksTheUniqueCountBeforeSaving() throws {
        try withStore { _, defaults in
            let ids = (0..<201).map { "app.\($0)" }
            var dock = ids
            let drawer = DrawerStore(defaults: defaults) {
                dock.map { ["tile-type": "file-tile", "tile-data": ["bundle-identifier": $0]] as [String: Any] }
            }
            XCTAssertTrue(drawer.bundleIDs.isEmpty)
            XCTAssertNil(defaults.object(forKey: "drawerBundleIDs"))
            dock = Array(ids.prefix(200)) + [ids[0]]
            XCTAssertTrue(drawer.restoreFromDock())
            dock = ids
            XCTAssertFalse(drawer.restoreFromDock())
            XCTAssertEqual(drawer.bundleIDs, Array(ids.prefix(200)))
            XCTAssertNil(defaults.object(forKey: "drawerBundleIDs.before200Limit"))
        }
    }

    func testInvalidDockPinsDoNotSeedOrReplaceTheDrawer() throws {
        try withStore { _, defaults in
            let tiles = ["ok", "bad id"].map {
                ["tile-type": "file-tile", "tile-data": ["bundle-identifier": $0]] as [String: Any]
            }
            let drawer = DrawerStore(defaults: defaults, readDockTiles: { tiles })
            XCTAssertTrue(drawer.bundleIDs.isEmpty)
            XCTAssertNil(defaults.object(forKey: "drawerBundleIDs"))
            drawer.add("existing")
            XCTAssertFalse(drawer.restoreFromDock())
            XCTAssertEqual(drawer.bundleIDs, ["existing"])
            XCTAssertEqual(defaults.stringArray(forKey: "drawerBundleIDs"), ["existing"])
        }
    }

    func testRoundTripPreservesCustomSettingsAndLeavesSystemAndHistoryUntouched() throws {
        try withStore { store, defaults in
            store.applyThemeDefaults(.windows10)
            store.setDockPanelHeight(DockPanelHeight(clamping: 35))
            store.setWindowPreviewLayout(.single)
            store.setStartIcon("apple")
            store.setRecordsAppUsage(false)
            store.setStartMenuPreferences(StartMenuPreferences(locked: true, listFraction: 0.6))
            defaults.set(["ja"], forKey: "AppleLanguages")
            let config = TaskbarConfiguration(store: store, startPins: ["com.apple.Music"], taskbarPins: [])
            let data = try config.encoded()
            XCTAssertEqual(try TaskbarConfiguration.decode(data), config)
            store.applyThemeDefaults(.windows11)
            store.setLaunchAtLogin(true)
            store.setNativeDockAutoHideDelay(2)
            defaults.set(["existing"], forKey: "startMenuRecentBundleIDs")
            store.applyConfiguration(try TaskbarConfiguration.decode(data))
            XCTAssertEqual(TaskbarThemePreferences(store: store), config.preferences)
            XCTAssertEqual(store.startMenuPreferences, config.startMenu)
            XCTAssertEqual(store.configuredLanguage, .japanese)
            XCTAssertFalse(store.recordsAppUsage)
            XCTAssertTrue(store.launchAtLogin)
            XCTAssertEqual(store.nativeDockAutoHideDelay, 2)
            XCTAssertEqual(defaults.stringArray(forKey: "startMenuRecentBundleIDs"), ["existing"])
            let restored = AppSettingsStore(defaults: defaults)
            XCTAssertEqual(TaskbarThemePreferences(store: restored), config.preferences)
            XCTAssertFalse(restored.recordsAppUsage)
        }
    }

    func testOlderConfigurationDefaultsToHorizontalPreviewsAndRejectsUnknownLayouts() throws {
        try withStore { store, _ in
            let config = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: config.encoded()) as? [String: Any])
            var preferences = try XCTUnwrap(json["preferences"] as? [String: Any])
            preferences.removeValue(forKey: "previewLayout")
            json["preferences"] = preferences
            store.setWindowPreviewLayout(.single)
            store.applyConfiguration(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
            XCTAssertEqual(store.windowPreviewLayout, .horizontal)
            preferences["previewLayout"] = "unknown"
            json["preferences"] = preferences
            XCTAssertThrowsError(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
        }
    }

    func testPinnedOrderLockRoundTripsAndMissingSettingRestoresUnlockedOrder() throws {
        try withStore { store, defaults in
            XCTAssertFalse(store.pinnedAppOrderLocked)
            store.applyThemeDefaults(.windows11)
            store.setPinnedAppOrderLocked(true)
            XCTAssertTrue(store.isThemeCustomized)
            XCTAssertTrue(AppSettingsStore(defaults: defaults).pinnedAppOrderLocked)
            let data = try TaskbarConfiguration(store: store, startPins: [], taskbarPins: ["app"]).encoded()
            store.applyThemeDefaults(.recommended)
            XCTAssertFalse(store.pinnedAppOrderLocked)
            store.applyConfiguration(try TaskbarConfiguration.decode(data))
            XCTAssertTrue(store.pinnedAppOrderLocked)

            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var preferences = try XCTUnwrap(json["preferences"] as? [String: Any])
            preferences.removeValue(forKey: "pinnedAppOrderLocked")
            json["preferences"] = preferences
            store.applyConfiguration(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
            XCTAssertFalse(store.pinnedAppOrderLocked)
            XCTAssertFalse(AppSettingsStore(defaults: defaults).pinnedAppOrderLocked)
        }
    }

    func testOlderConfigurationWithoutClickAndWheelChoicesRestoresDefaults() throws {
        try withStore { store, _ in
            store.setMinimizesFrontWindowOnClick(false)
            store.setStripWheelSpeed(.slow)
            let config = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])
            XCTAssertEqual(config.preferences.frontClickMinimizes, false)
            XCTAssertEqual(config.preferences.wheelSpeed, .slow)
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: config.encoded()) as? [String: Any])
            var preferences = try XCTUnwrap(json["preferences"] as? [String: Any])
            preferences.removeValue(forKey: "frontClickMinimizes")
            preferences.removeValue(forKey: "wheelSpeed")
            json["preferences"] = preferences
            store.applyConfiguration(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
            XCTAssertTrue(store.minimizesFrontWindowOnClick)
            XCTAssertEqual(store.stripWheelSpeed, .normal)

            store.applyConfiguration(config)
            XCTAssertFalse(store.minimizesFrontWindowOnClick)
            XCTAssertEqual(store.stripWheelSpeed, .slow)

            preferences["wheelSpeed"] = "unknown"
            json["preferences"] = preferences
            XCTAssertThrowsError(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
        }
    }

    func testImportWithoutPNGRemovesPreviousImageFromMemoryStorageAndExport() throws {
        try withStore { store, defaults in
            store.applyThemeDefaults(.recommended)
            let value = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])
            XCTAssertNil(value.startIconPNG)
            let png = try imageData(width: 64, height: 32)

            for appliesWhileStopped in [false, true] {
                store.setStartIcon("png", png: png)
                store.setStartIcon("apple")
                XCTAssertEqual(store.startIconPNG, png)
                if appliesWhileStopped {
                    try value.applyWhileStopped(defaults: defaults)
                } else {
                    store.applyConfiguration(value)
                    XCTAssertNil(store.startIconPNG)
                }
                let reloaded = AppSettingsStore(defaults: defaults)
                XCTAssertNil(reloaded.startIconPNG)
                XCTAssertEqual(reloaded.startIcon, value.preferences.startIcon)
                let exported = try TaskbarConfiguration(
                    store: reloaded,
                    startPins: [],
                    taskbarPins: []
                ).encoded()
                XCTAssertNil(try TaskbarConfiguration.decode(exported).startIconPNG)
            }
        }
    }

    func testRejectsWrongVersionRangesUnknownEnumsAndOversizedPayloadBeforeApplying() throws {
        try withStore { store, _ in
            store.applyThemeDefaults(.recommended)
            let config = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])
            var json = try XCTUnwrap(JSONSerialization.jsonObject(with: config.encoded()) as? [String: Any])
            json["version"] = 2
            XCTAssertThrowsError(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
            json["version"] = 1
            var prefs = try XCTUnwrap(json["preferences"] as? [String: Any])
            prefs["menuScale"] = 10000
            json["preferences"] = prefs
            XCTAssertThrowsError(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
            prefs["menuScale"] = 100
            prefs["appearance"] = "unknown"
            json["preferences"] = prefs
            XCTAssertThrowsError(try TaskbarConfiguration.decode(JSONSerialization.data(withJSONObject: json)))
            XCTAssertThrowsError(
                try TaskbarConfiguration.decode(Data(repeating: 32, count: TaskbarConfiguration.maximumBytes + 1))
            )
            XCTAssertEqual(store.theme, .recommended)
            XCTAssertEqual(store.startMenuScale, 100)
        }
    }

    func testImportedPNGAndConflictingShortcutsAreRejected() throws {
        try withStore { store, _ in
            store.applyThemeDefaults(.recommended)
            store.setStartIcon("png", png: Data("not a png".utf8))
            XCTAssertThrowsError(try TaskbarConfiguration(store: store, startPins: [], taskbarPins: []).validate())
        }
        try withStore { store, _ in
            store.setStartIcon("apps")
            let edge = GlobalHotKeyShortcut.edgeAutoHideMode
            store.setStartMenuShortcut(
                StoredHotKeyShortcut(
                    keyCode: edge.keyCode,
                    carbonModifiers: edge.carbonModifiers,
                    glyphs: edge.displayGlyphs
                )
            )
            XCTAssertThrowsError(try TaskbarConfiguration(store: store, startPins: [], taskbarPins: []).validate()) {
                guard case ConfigurationError.invalidShortcut = $0 else {
                    return XCTFail("단축키 충돌 오류가 필요함: \($0)")
                }
            }
        }
    }

    func testImportedShortcutKeyCodesRespectThePersistenceLimit() throws {
        try withStore { store, defaults in
            let config = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])
            let baseline = try XCTUnwrap(JSONSerialization.jsonObject(with: config.encoded()) as? [String: Any])
            for field in ["taskbarShortcut", "startMenuShortcut"] {
                for code: UInt32 in [40, 0xFFFF, 0x10000, .max] {
                    var json = baseline
                    json[field] = [
                        "keyCode": code,
                        "carbonModifiers": GlobalHotKeyShortcut.edgeAutoHideMode.carbonModifiers,
                        "glyphs": "⌥⇧⌘K",
                    ]
                    let data = try JSONSerialization.data(withJSONObject: json)
                    if code <= 0xFFFF {
                        try TaskbarConfiguration.decode(data).applyWhileStopped(defaults: defaults)
                        let reloaded = AppSettingsStore(defaults: defaults)
                        let shortcut =
                            field == "taskbarShortcut" ? reloaded.edgeToggleShortcut : reloaded.startMenuShortcut
                        XCTAssertEqual(shortcut?.keyCode, code)
                    } else {
                        XCTAssertThrowsError(try TaskbarConfiguration.decode(data)) {
                            guard case ConfigurationError.invalidShortcut = $0 else {
                                return XCTFail("저장 범위 밖 단축키 거절이 필요함: \($0)")
                            }
                        }
                    }
                }
            }
        }
    }

    func testPresetApplicationPreservesRecordingChoiceAndResetsMenuLayout() throws {
        try withStore { store, _ in
            store.setRecordsAppUsage(false)
            store.setStartMenuPreferences(StartMenuPreferences(locked: true, listFraction: 0.7))
            store.applyThemeDefaults(.windows11)
            XCTAssertFalse(store.recordsAppUsage)
            XCTAssertEqual(store.startMenuPreferences, StartMenuPreferences())
        }
    }

    /// 외부 JSON과 직접 적용 모두 원본 비트맵 대신 시작 버튼 크기의 PNG 저장.
    func testLargePNGIsNormalizedBeforeDecodeExportAndApplication() throws {
        try withStore { store, defaults in
            store.applyThemeDefaults(.recommended)
            let image = try XCTUnwrap(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: 4096,
                    pixelsHigh: 2048,
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                )
            )
            let original = try XCTUnwrap(image.representation(using: .png, properties: [:]))
            store.setStartIcon("png", png: original)
            let config = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])

            // 내보내기 정규화를 거치지 않은 외부 JSON 재현.
            let decoded = try TaskbarConfiguration.decode(JSONEncoder().encode(config))
            try assertIconSize(decoded.startIconPNG, width: 256, height: 128)
            store.applyConfiguration(decoded)
            try assertIconSize(store.startIconPNG, width: 256, height: 128)

            try config.applyWhileStopped(defaults: defaults)
            try assertIconSize(AppSettingsStore(defaults: defaults).startIconPNG, width: 256, height: 128)
            let exported = try JSONDecoder().decode(TaskbarConfiguration.self, from: config.encoded())
            try assertIconSize(exported.startIconPNG, width: 256, height: 128)
            XCTAssertEqual(try TaskbarConfiguration.decode(decoded.encoded()), decoded)
        }
    }

    func testSmallPNGPreservesEncodedBytesAcrossRepeatedNormalization() throws {
        let data = try imageData(width: 64, height: 32)
        XCTAssertEqual(try StartIconPNG.normalized(data), data)
        XCTAssertEqual(try StartIconPNG.normalized(StartIconPNG.normalized(data)), data)
    }

    func testLargePNGIsReducedWithItsAspectRatio() throws {
        let data = try imageData(width: 1024, height: 512)
        let normalized = try StartIconPNG.normalized(data)
        try assertIconSize(normalized, width: 256, height: 128)
        XCTAssertEqual(try StartIconPNG.normalized(normalized), normalized)
    }

    func testInvalidAndOversizedPNGDataIsRejected() throws {
        for data in [
            Data(),
            Data("not an image".utf8),
            try imageData(width: 32, height: 32, type: .jpeg),
            Data(repeating: 0, count: StartIconPNG.maximumBytes + 1),
        ] {
            XCTAssertThrowsError(try StartIconPNG.normalized(data)) { error in
                guard case ConfigurationError.invalid = error else {
                    return XCTFail("예상하지 않은 오류: \(error)")
                }
            }
        }
    }

    func testPNGDimensionsAreBoundedBeforeScaling() throws {
        try assertIconSize(StartIconPNG.normalized(imageData(width: 8192, height: 32)), width: 256, height: 1)
        XCTAssertThrowsError(try StartIconPNG.normalized(imageData(width: 8193, height: 1)))
        XCTAssertThrowsError(try StartIconPNG.normalized(imageData(width: 1, height: 8193)))
    }

    func testBuiltInStartIconsRoundTripWithoutCustomPNG() throws {
        try withStore { store, defaults in
            for key in ["startMenu", "default", "win10", "win11", "launchpad", "apps", "grid", "apple", "menu"] {
                store.setStartIcon(key)
                let config = TaskbarConfiguration(store: store, startPins: [], taskbarPins: [])
                let decoded = try TaskbarConfiguration.decode(config.encoded())
                XCTAssertNil(decoded.startIconPNG)
                store.setStartIcon(key == "grid" ? "menu" : "grid")
                store.applyConfiguration(decoded)
                XCTAssertEqual(AppSettingsStore(defaults: defaults).startIcon, key)
            }
            store.setStartIcon("unknown")
            XCTAssertThrowsError(try TaskbarConfiguration(store: store, startPins: [], taskbarPins: []).encoded())
        }
    }

    func testChangingStartIconKeepsImportedPNGAvailableAfterReload() throws {
        let suite = "TaskbarConfigurationTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(store.startIcon, "startMenu")
        XCTAssertNil(store.startIconPNG)
        let data = try StartIconPNG.normalized(imageData(width: 512, height: 256))
        store.setStartIcon("png", png: data)
        for key in [
            "png", "startMenu", "default", "win10", "win11", "launchpad", "apps", "grid", "apple", "menu", "unknown",
        ] {
            store.setStartIcon(key)
            let reloaded = AppSettingsStore(defaults: defaults)
            XCTAssertEqual(reloaded.startIcon, key)
            XCTAssertEqual(reloaded.startIconPNG, data)
        }
        store.setStartIcon("png")
        let reloaded = AppSettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.startIcon, "png")
        try assertIconSize(XCTUnwrap(reloaded.startIconPNG), width: 256, height: 128)
    }

    private func imageData(width: Int, height: Int, type: NSBitmapImageRep.FileType = .png) throws -> Data {
        let image = try XCTUnwrap(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: width,
                pixelsHigh: height,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )
        return try XCTUnwrap(image.representation(using: type, properties: [:]))
    }

    private func assertIconSize(_ data: Data?, width: Int, height: Int) throws {
        let data = try XCTUnwrap(data)
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(image.width, width)
        XCTAssertEqual(image.height, height)
    }
}
