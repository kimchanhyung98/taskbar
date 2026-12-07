import ApplicationServices
import Combine
import XCTest

@MainActor
final class BadgeStoreTests: XCTestCase {
    private let mail = "com.apple.mail"
    private let editor = "com.apple.TextEdit"
    private let chat = "com.tencent.xinWeChat"

    private func show(_ ids: Set<String>, in store: BadgeStore) {
        store.setRunningBundleIDs(ids)
        store.setDisplayedBundleIDs(ids, for: "main")
        store.setVisibleSurfaces(["main"])
    }

    private func readOnce(_ store: BadgeStore) async {
        store.readOnceForTesting()
        await waitUntil { !store.isReadingForTesting }
    }

    private func sample(_ badges: [String: String], with reader: StubBadgeReader, in store: BadgeStore) async {
        reader.targetedResult = .ok(badges)
        await readOnce(store)
    }

    func testBadgeAttentionCoalescesChangesAndAcknowledgesOnlyTheActivatedApp() async throws {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "3"], tileIDs: [mail, chat])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail, chat], in: store)
        store.setAttentionEnabled(true)
        await readOnce(store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)

        await sample([mail: "4", chat: "•"], with: reader, in: store)
        let original = store.attentionByBundleID
        guard case .pulsing = try XCTUnwrap(original[mail]), case .pulsing = try XCTUnwrap(original[chat]) else {
            return XCTFail("두 앱 모두 새 알림을 강조해야 한다")
        }
        await sample([mail: "5", chat: "•"], with: reader, in: store)
        XCTAssertEqual(store.attentionByBundleID, original)
        store.acknowledgeActivation(of: mail)
        XCTAssertNil(store.attentionByBundleID[mail])
        XCTAssertEqual(store.attentionByBundleID[chat], original[chat])
        XCTAssertEqual(store.badgesByBundleID, [mail: "5", chat: "•"])
        await sample([mail: "6", chat: "•"], with: reader, in: store)
        XCTAssertNil(store.attentionByBundleID[mail])
        store.acknowledgeActivation(of: editor)
        await sample([mail: "6"], with: reader, in: store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
        XCTAssertEqual(store.badgesByBundleID, [mail: "6"])
    }

    func testActivationBetweenReadsRebaselinesOnlyTheVisitedApp() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "1", chat: "1"], tileIDs: [mail, chat])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail, chat], in: store)
        store.setAttentionEnabled(true)
        store.setReduceMotion(true)
        await readOnce(store)

        store.acknowledgeActivation(of: mail)
        store.acknowledgeActivation(of: editor)
        await sample([mail: "2", chat: "2"], with: reader, in: store)
        XCTAssertNil(store.attentionByBundleID[mail])
        XCTAssertEqual(store.attentionByBundleID[chat], .held)
        XCTAssertEqual(store.badgesByBundleID[mail], "2")

        await sample([mail: "3", chat: "2"], with: reader, in: store)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)
    }

    func testReducedMotionOnlyHighlightsComparableIncreasesOrNewBadges() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "•"], tileIDs: [mail])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail], in: store)
        store.setAttentionEnabled(true)
        store.setReduceMotion(true)
        await readOnce(store)

        for label in ["•", "7", "6", "99+", "5", "•", "1"] {
            await sample([mail: label], with: reader, in: store)
            XCTAssertNil(store.attentionByBundleID[mail], label)
            XCTAssertEqual(store.badgesByBundleID[mail], label)
        }
        await sample([mail: "2"], with: reader, in: store)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)
        await sample([:], with: reader, in: store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
        await sample([mail: "•"], with: reader, in: store)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)
        store.setRunningBundleIDs([])
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
    }

    func testZeroCountCanIncreaseButDoesNotCreateAttentionByItself() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "0"], tileIDs: [mail])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail], in: store)
        store.setAttentionEnabled(true)
        store.setReduceMotion(true)
        await readOnce(store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)

        await sample([mail: "1"], with: reader, in: store)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)
        await sample([:], with: reader, in: store)
        await sample([mail: "0"], with: reader, in: store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
    }

    func testNewNonCountBadgeHighlightsAfterAnEmptyBaseline() async {
        for label in ["paused", "99+", "•"] {
            let reader = StubBadgeReader()
            reader.setDockBadges([:], tileIDs: [mail])
            let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
            show([mail], in: store)
            store.setAttentionEnabled(true)
            store.setReduceMotion(true)
            await readOnce(store)

            await sample([mail: label], with: reader, in: store)
            XCTAssertEqual(store.attentionByBundleID[mail], .held, label)
            XCTAssertEqual(store.badgesByBundleID[mail], label)
        }
    }

    func testAttentionRebaselinesAfterMissingTileAndReadFailure() async {
        let reader = StubBadgeReader()
        let uptime = BadgeUptimeBox(value: 100)
        reader.setDockBadges([:], tileIDs: [mail])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { uptime.value })
        show([mail], in: store)
        store.setAttentionEnabled(true)
        store.setReduceMotion(true)
        await readOnce(store)

        reader.setDockBadges([:], tileIDs: [])
        uptime.value = 111
        await readOnce(store)
        reader.setDockBadges([mail: "9"], tileIDs: [mail])
        uptime.value = 122
        await readOnce(store)
        XCTAssertNil(store.attentionByBundleID[mail])
        XCTAssertEqual(store.badgesByBundleID[mail], "9")

        await sample([:], with: reader, in: store)
        reader.targetedResult = .cacheInvalid
        await readOnce(store)
        reader.fullWalkResult = DockBadgeWalkOutcome(badges: [:], cache: nil, pathToBundleID: [:])
        await readOnce(store)
        reader.setDockBadges([mail: "1"], tileIDs: [mail])
        await readOnce(store)
        XCTAssertNil(store.attentionByBundleID[mail])
        await sample([mail: "2"], with: reader, in: store)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)
    }

    func testMissingDockTilePreservesBadgeAndAttentionUntilItsLabelCanBeRead() async {
        let reader = StubBadgeReader()
        let uptime = BadgeUptimeBox(value: 100)
        reader.setDockBadges([:], tileIDs: [mail, chat])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { uptime.value })
        show([mail, chat], in: store)
        store.setAttentionEnabled(true)
        store.setReduceMotion(true)
        await readOnce(store)
        await sample([mail: "•", chat: "1"], with: reader, in: store)

        reader.setDockBadges([:], tileIDs: [chat])
        uptime.value = 111
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [mail: "•"])
        XCTAssertEqual(store.attentionByBundleID, [mail: .held])
        await sample([:], with: reader, in: store)
        XCTAssertEqual(store.badgesByBundleID, [mail: "•"])
        XCTAssertEqual(store.attentionByBundleID, [mail: .held])

        reader.setDockBadges([:], tileIDs: [mail, chat])
        uptime.value = 122
        await readOnce(store)
        XCTAssertTrue(store.badgesByBundleID.isEmpty)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
    }

    func testVisibilityAndSettingChangesDoNotReplayUnobservedBadges() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([:], tileIDs: [mail])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail], in: store)
        store.setAttentionEnabled(true)
        await readOnce(store)
        store.setVisibleSurfaces([])
        store.setVisibleSurfaces(["main"])
        await sample([mail: "1"], with: reader, in: store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
        await sample([mail: "2"], with: reader, in: store)
        XCTAssertNotNil(store.attentionByBundleID[mail])
        store.setReduceMotion(true)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)
        store.setReduceMotion(false)
        XCTAssertEqual(store.attentionByBundleID[mail], .held)

        store.setAttentionEnabled(false)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
        reader.targetedResult = .ok([mail: "3"])
        store.readOnceForTesting()
        store.setAttentionEnabled(true)
        await waitUntil { !store.isReadingForTesting }
        await sample([mail: "4"], with: reader, in: store)
        XCTAssertTrue(store.attentionByBundleID.isEmpty)
        await sample([mail: "5"], with: reader, in: store)
        XCTAssertNotNil(store.attentionByBundleID[mail])
    }

    func testDelayedSampleCannotRearmAnAppActivatedDuringTheRead() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([:], tileIDs: [mail, chat])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail, chat], in: store)
        store.setAttentionEnabled(true)
        store.setReduceMotion(true)
        await readOnce(store)
        reader.targetedResult = .ok([mail: "1", chat: "•"])
        store.readOnceForTesting()
        store.acknowledgeActivation(of: mail)
        store.acknowledgeActivation(of: editor)
        await waitUntil { !store.isReadingForTesting }
        XCTAssertNil(store.attentionByBundleID[mail])
        XCTAssertEqual(store.attentionByBundleID[chat], .held)
        await sample([mail: "1", chat: "•"], with: reader, in: store)
        XCTAssertNil(store.attentionByBundleID[mail])
    }

    func testPulseSettlesWithoutAdditionalBadgeReads() async throws {
        let reader = StubBadgeReader()
        reader.setDockBadges([:], tileIDs: [mail])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([mail], in: store)
        store.setAttentionEnabled(true)
        await readOnce(store)
        await sample([mail: "•"], with: reader, in: store)
        guard case .pulsing = try XCTUnwrap(store.attentionByBundleID[mail]) else {
            return XCTFail("새 알림에는 깜빡임을 먼저 표시해야 한다")
        }
        let settled = expectation(description: "두 번 깜빡인 뒤 확인 대기")
        let observer = store.$attentionByBundleID.first { $0[self.mail] == .held }.sink { _ in settled.fulfill() }
        defer { observer.cancel() }
        await fulfillment(of: [settled], timeout: 5)
        XCTAssertEqual(reader.fullWalkCount, 1)
        XCTAssertEqual(reader.targetedCount, 1)
    }

    func testFullWalkAndTargetedReadsIncludeMailAndOrdinaryAppsOnVisibleSurfaces() async {
        let reader = StubBadgeReader()
        let badges = [mail: "12", editor: "•", chat: "3", "hidden-only": "7", "not-running": "4"]
        reader.setDockBadges(badges)
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        store.setRunningBundleIDs([mail, editor, chat, "hidden-only"])
        store.setDisplayedBundleIDs([mail, chat, "not-running"], for: "main")
        store.setDisplayedBundleIDs([editor, chat], for: "second")
        store.setDisplayedBundleIDs(["hidden-only"], for: "hidden")
        store.setVisibleSurfaces(["main", "second"])

        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [mail: "12", editor: "•", chat: "3"])
        reader.targetedResult = .ok([mail: "99+", editor: "1", chat: "5"])
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [mail: "99+", editor: "1", chat: "5"])
        XCTAssertEqual(reader.fullWalkCount, 1)
        XCTAssertEqual(reader.targetedBatches.count, 1)
        XCTAssertEqual(reader.targetedBatches.first?.count, 3)
        XCTAssertEqual(Set(reader.targetedBatches.first ?? []), [mail, editor, chat])
    }

    func testEmptyReadableSetMakesZeroReads() async {
        let reader = StubBadgeReader()
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        store.setDisplayedBundleIDs([mail], for: "main")
        store.setVisibleSurfaces(["main"])
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 0)
        XCTAssertEqual(reader.targetedCount, 0)
        XCTAssertTrue(store.badgesByBundleID.isEmpty)
    }

    func testStoppingAnAppAndRemovingItsLastDisplayedItemImmediatelyDropsItsBadge() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "3", editor: "1", chat: "4"])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        store.setRunningBundleIDs([mail, editor, chat])
        store.setDisplayedBundleIDs([mail, editor], for: "main")
        store.setDisplayedBundleIDs([mail, chat], for: "second")
        store.setVisibleSurfaces(["main", "second"])
        await readOnce(store)

        store.setRunningBundleIDs([mail, editor])
        XCTAssertEqual(store.badgesByBundleID, [mail: "3", editor: "1"])
        store.setDisplayedBundleIDs([], for: "main")
        XCTAssertEqual(store.badgesByBundleID, [mail: "3"])
        store.removeSurface("second")
        XCTAssertTrue(store.badgesByBundleID.isEmpty)
    }

    func testFullAndTargetedReadsRotateThroughFourAppsAndMergeOnlyRequestedBadges() async {
        let ids = (0..<8).map { "app-\($0)" }
        let original = Dictionary(uniqueKeysWithValues: ids.map { ($0, "original") })
        let updated = Dictionary(
            uniqueKeysWithValues: ids.enumerated().compactMap { index, id in
                index.isMultiple(of: 2) ? (id, "updated") : nil
            }
        )
        let reader = StubBadgeReader()
        reader.setDockBadges(original)
        reader.targetedResult = .ok(original)
        let uptime = BadgeUptimeBox(value: 100)
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { uptime.value })
        show(Set(ids), in: store)
        await readOnce(store)
        let firstBatch = reader.fullWalkBatches.first ?? []
        XCTAssertEqual(firstBatch.count, 4)
        XCTAssertEqual(store.badgesByBundleID, original.filter { firstBatch.contains($0.key) })
        await readOnce(store)
        let secondBatch = Set(reader.targetedBatches.first ?? [])
        XCTAssertEqual(secondBatch.count, 4)
        XCTAssertEqual(firstBatch.union(secondBatch), Set(ids))
        XCTAssertEqual(store.badgesByBundleID, original)

        reader.setDockBadges(updated, tileIDs: Set(ids))
        reader.targetedResult = .ok(updated)
        uptime.value = 111
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 2)
        let rewalkBatch = reader.fullWalkBatches.last ?? []
        XCTAssertEqual(rewalkBatch.count, 4)
        var expected = original
        for id in rewalkBatch { expected[id] = updated[id] }
        XCTAssertEqual(store.badgesByBundleID, expected)

        await readOnce(store)
        let lastBatch = Set(reader.targetedBatches.last ?? [])
        XCTAssertEqual(lastBatch.count, 4)
        XCTAssertEqual(rewalkBatch.union(lastBatch), Set(ids))
        XCTAssertEqual(store.badgesByBundleID, updated)
    }

    func testContextChangedDuringReadDiscardsStaleResultsEvenAfterTheAppReturns() async {
        for startsWithCache in [false, true] {
            let reader = StubBadgeReader()
            let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
            show([mail], in: store)
            if startsWithCache {
                reader.setDockBadges([mail: "previous"])
                await readOnce(store)
            }
            reader.setDockBadges([mail: "stale"])
            reader.targetedResult = .ok([mail: "stale"])
            store.readOnceForTesting()
            XCTAssertTrue(store.isReadingForTesting)
            store.setDisplayedBundleIDs([], for: "main")
            store.setDisplayedBundleIDs([mail], for: "main")
            await waitUntil { !store.isReadingForTesting }
            XCTAssertNil(store.badgesByBundleID[mail])
            reader.setDockBadges([mail: "current"])
            reader.targetedResult = .ok([mail: "current"])
            await readOnce(store)
            XCTAssertEqual(store.badgesByBundleID, [mail: "current"])
        }
    }

    func testCacheInvalidKeepsPreviousBadgesAndRewalksNextTick() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([chat: "3"])
        reader.targetedResult = .cacheInvalid
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([chat], in: store)
        await readOnce(store)
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [chat: "3"])
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 2)
    }

    func testUnreadableFullWalkPreservesBadgesAndRetriesBeforeApplyingConfirmedAbsence() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "12", chat: "•"])
        let uptime = BadgeUptimeBox(value: 100)
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { uptime.value })
        show([mail, chat], in: store)
        await readOnce(store)

        reader.fullWalkResult = DockBadgeWalkOutcome(badges: [:], cache: nil, pathToBundleID: [:])
        uptime.value = 111
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [mail: "12", chat: "•"])
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [mail: "12", chat: "•"])
        XCTAssertEqual(reader.fullWalkCount, 3)
        XCTAssertEqual(reader.targetedCount, 0)

        reader.setDockBadges([chat: "•"], tileIDs: [mail, chat])
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [chat: "•"])
        XCTAssertEqual(reader.fullWalkCount, 4)
    }

    func testNewlyRunningDisplayedAppTriggersRewalk() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([chat: "3"])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([chat], in: store)
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 1)

        reader.setDockBadges([chat: "3", mail: "12"])
        store.setDisplayedBundleIDs([chat, mail], for: "main")
        store.setRunningBundleIDs([chat, mail])
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 2)
        XCTAssertEqual(store.badgesByBundleID, [chat: "3", mail: "12"])
    }

    func testDiscardedRewalkRetriesForTheRemainingUncachedApp() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([chat: "3"])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        show([chat], in: store)
        await readOnce(store)

        reader.setDockBadges([chat: "3", mail: "12"])
        show([chat, mail], in: store)
        store.readOnceForTesting()
        store.setDisplayedBundleIDs([mail], for: "main")
        await waitUntil { !store.isReadingForTesting }
        XCTAssertEqual(reader.fullWalkCount, 2)
        XCTAssertNil(store.badgesByBundleID[mail])

        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 3)
        XCTAssertEqual(store.badgesByBundleID, [mail: "12"])
    }

    func testSelfHealRewalksAfterInterval() async {
        let uptime = BadgeUptimeBox(value: 100)
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "3"])
        reader.targetedResult = .ok([mail: "3"])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { uptime.value })
        show([mail], in: store)
        await readOnce(store)
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 1)
        XCTAssertEqual(reader.targetedCount, 1)
        uptime.value = 111
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount, 2)
    }

    func testLegacyKillSwitchReadsFullTreeUnscoped() async {
        let reader = StubBadgeReader()
        reader.legacyResult = [chat: "3", mail: "12"]
        let store = BadgeStore(reader: reader, targetedEnabled: false, uptimeProvider: { 100 })
        await readOnce(store)
        XCTAssertEqual(store.badgesByBundleID, [chat: "3", mail: "12"])
        XCTAssertEqual(reader.legacyCount, 1)
    }

    func testQueuedTimerReadCannotStartAfterTheStoreStops() async {
        for targeted in [false, true] {
            let reader = StubBadgeReader()
            reader.setDockBadges([mail: "3"])
            reader.legacyResult = [mail: "3"]
            let store = BadgeStore(reader: reader, targetedEnabled: targeted, uptimeProvider: { 100 })
            show([mail], in: store)
            store.start()
            await waitUntil { !store.isReadingForTesting }
            let readCount = reader.fullWalkCount + reader.targetedCount + reader.legacyCount

            let queuedRead = store.scheduleReadForTesting()
            store.stop()
            await queuedRead.value

            XCTAssertFalse(store.isReadingForTesting)
            XCTAssertEqual(reader.fullWalkCount + reader.targetedCount + reader.legacyCount, readCount)
        }
    }

    func testLegacyReadFinishingAfterStopCannotPublishItsResult() async {
        let reader = StubBadgeReader()
        reader.legacyResult = [mail: "stale"]
        let store = BadgeStore(reader: reader, targetedEnabled: false, uptimeProvider: { 100 })
        defer { store.stop() }
        store.start()
        XCTAssertTrue(store.isReadingForTesting)
        store.stop()
        await waitUntil { !store.isReadingForTesting }
        XCTAssertTrue(store.badgesByBundleID.isEmpty)

        reader.legacyResult = [mail: "current"]
        store.start()
        await waitUntil { !store.isReadingForTesting }
        XCTAssertEqual(store.badgesByBundleID, [mail: "current"])
        XCTAssertEqual(reader.legacyCount, 2)
    }

    func testStartStaysPausedUntilARunningAppAppearsOnAVisibleSurface() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([mail: "3"])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        defer { store.stop() }
        store.setRunningBundleIDs([mail])
        store.setDisplayedBundleIDs([mail], for: "main")
        store.start()
        XCTAssertFalse(store.isTimerRunningForTesting)
        XCTAssertEqual(reader.fullWalkCount, 0)
        store.setVisibleSurfaces(["main"])
        XCTAssertTrue(store.isTimerRunningForTesting)
        await waitUntil { !store.isReadingForTesting && reader.fullWalkCount == 1 }
        XCTAssertEqual(store.badgesByBundleID, [mail: "3"])
    }

    func testHiddenTaskbarPausesAndResumeReadsImmediately() async {
        let reader = StubBadgeReader()
        reader.setDockBadges([editor: "3"])
        reader.targetedResult = .ok([editor: "3"])
        let store = BadgeStore(reader: reader, targetedEnabled: true, uptimeProvider: { 100 })
        defer { store.stop() }
        show([editor], in: store)
        store.start()
        await waitUntil { !store.isReadingForTesting && reader.fullWalkCount == 1 }

        store.setVisibleSurfaces([])
        XCTAssertFalse(store.isTimerRunningForTesting)
        XCTAssertEqual(store.badgesByBundleID, [editor: "3"])
        let readsWhileHidden = reader.fullWalkCount + reader.targetedCount
        await readOnce(store)
        XCTAssertEqual(reader.fullWalkCount + reader.targetedCount, readsWhileHidden)

        store.setVisibleSurfaces(["main"])
        XCTAssertTrue(store.isTimerRunningForTesting)
        await waitUntil { !store.isReadingForTesting }
        XCTAssertEqual(reader.fullWalkCount + reader.targetedCount, readsWhileHidden + 1)
        XCTAssertEqual(store.badgesByBundleID, [editor: "3"])
    }

    func testPauseKillSwitchKeepsTimerRunning() {
        let reader = StubBadgeReader()
        let store = BadgeStore(reader: reader, targetedEnabled: true, pauseEnabled: false, uptimeProvider: { 100 })
        defer { store.stop() }
        store.start()
        XCTAssertTrue(store.isTimerRunningForTesting)
        XCTAssertEqual(reader.fullWalkCount, 0)
        XCTAssertEqual(reader.targetedCount, 0)
    }

    private func waitUntil(
        timeoutNanoseconds: UInt64 = 2_000_000_000,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let start = DispatchTime.now().uptimeNanoseconds
        while !condition(), DispatchTime.now().uptimeNanoseconds - start < timeoutNanoseconds {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(condition())
    }
}

final class DockBadgeReaderTests: XCTestCase {
    func testFullWalkRejectsChildrenURLAndStatusReadFailuresWithoutPublishingPartialResults() {
        for (node, attribute) in [
            (BadgeAXFixture.dockPID, kAXChildrenAttribute),
            (BadgeAXFixture.listPID, kAXChildrenAttribute),
            (BadgeAXFixture.firstItemPID, kAXURLAttribute),
            (BadgeAXFixture.secondItemPID, "AXStatusLabel"),
        ] {
            for error in [AXError.cannotComplete, .invalidUIElement, .failure] {
                let fixture = BadgeAXFixture()
                fixture.set(error, value: nil, for: node, attribute: attribute)
                let outcome = fixture.reader.fullWalk(
                    previousPathMap: fixture.pathMap,
                    statusBundleIDs: fixture.bundleIDs
                )
                XCTAssertNil(outcome.cache, "\(attribute): \(error.rawValue)")
                XCTAssertTrue(outcome.badges.isEmpty)
                XCTAssertEqual(outcome.pathToBundleID, fixture.pathMap)
            }
        }
    }

    func testMalformedChildrenAndURLValuesInvalidateTheFullWalk() {
        for (node, attribute) in [
            (BadgeAXFixture.dockPID, kAXChildrenAttribute),
            (BadgeAXFixture.listPID, kAXChildrenAttribute),
            (BadgeAXFixture.firstItemPID, kAXURLAttribute),
        ] {
            let fixture = BadgeAXFixture()
            fixture.set(.success, value: "unexpected" as CFString, for: node, attribute: attribute)
            let outcome = fixture.reader.fullWalk(
                previousPathMap: fixture.pathMap,
                statusBundleIDs: fixture.bundleIDs
            )
            XCTAssertNil(outcome.cache, attribute)
            XCTAssertTrue(outcome.badges.isEmpty)
        }
    }

    func testSuccessfulEmptyChildrenAndNonAppItemsRemainValidAbsence() throws {
        for node in [BadgeAXFixture.dockPID, BadgeAXFixture.listPID] {
            let fixture = BadgeAXFixture()
            fixture.set(.success, value: [] as CFArray, for: node, attribute: kAXChildrenAttribute)
            let outcome = fixture.reader.fullWalk(
                previousPathMap: fixture.pathMap,
                statusBundleIDs: fixture.bundleIDs
            )
            XCTAssertNotNil(outcome.cache)
            XCTAssertTrue(outcome.badges.isEmpty)
        }
        for error in [AXError.noValue, .attributeUnsupported] {
            let fixture = BadgeAXFixture()
            fixture.set(error, value: nil, for: BadgeAXFixture.secondItemPID, attribute: kAXURLAttribute)
            let outcome = fixture.reader.fullWalk(
                previousPathMap: fixture.pathMap,
                statusBundleIDs: fixture.bundleIDs
            )
            XCTAssertEqual(Set(try XCTUnwrap(outcome.cache).elementsByBundleID.keys), [fixture.firstBundleID])
            XCTAssertEqual(outcome.badges, [fixture.firstBundleID: "12"])
        }
        let fixture = BadgeAXFixture()
        fixture.set(
            .success,
            value: URL(fileURLWithPath: "/dev/null") as CFURL,
            for: BadgeAXFixture.secondItemPID,
            attribute: kAXURLAttribute
        )
        let outcome = fixture.reader.fullWalk(previousPathMap: fixture.pathMap, statusBundleIDs: fixture.bundleIDs)
        XCTAssertNotNil(outcome.cache)
        XCTAssertEqual(outcome.badges, [fixture.firstBundleID: "12"])
    }

    func testFullWalkAndTargetedReadShareTheConfirmedEmptyStatusRules() throws {
        let cases: [(AXError, CFTypeRef?)] = [
            (.success, " \n\t " as CFString),
            (.success, NSNumber(value: 9)),
            (.success, nil),
            (.noValue, nil),
            (.attributeUnsupported, nil),
        ]
        for (error, value) in cases {
            let fixture = BadgeAXFixture()
            fixture.set(error, value: value, for: BadgeAXFixture.firstItemPID, attribute: "AXStatusLabel")
            let outcome = fixture.reader.fullWalk(
                previousPathMap: fixture.pathMap,
                statusBundleIDs: [fixture.firstBundleID]
            )
            let cache = try XCTUnwrap(outcome.cache)
            XCTAssertTrue(outcome.badges.isEmpty)
            XCTAssertEqual(
                fixture.reader.targetedRead(cache: cache, bundleIDs: [fixture.firstBundleID], previousBadges: [:]),
                .ok([:])
            )
        }
    }

    func testFullWalkPreservesStatusTextAndReadsOnlyRequestedAppBadges() throws {
        for text in [" • ", " 99+\n", " paused "] {
            let fixture = BadgeAXFixture()
            fixture.set(.success, value: text as CFString, for: BadgeAXFixture.firstItemPID, attribute: "AXStatusLabel")
            fixture.set(.cannotComplete, value: nil, for: BadgeAXFixture.secondItemPID, attribute: "AXStatusLabel")
            let outcome = fixture.reader.fullWalk(
                previousPathMap: fixture.pathMap,
                statusBundleIDs: [fixture.firstBundleID]
            )
            let expected = text.trimmingCharacters(in: .whitespacesAndNewlines)
            XCTAssertEqual(outcome.badges, [fixture.firstBundleID: expected])
            let cache = try XCTUnwrap(outcome.cache)
            XCTAssertEqual(Set(cache.elementsByBundleID.keys), fixture.bundleIDs)
            XCTAssertEqual(
                fixture.reader.targetedRead(
                    cache: cache,
                    bundleIDs: [fixture.firstBundleID],
                    previousBadges: outcome.badges
                ),
                .ok(outcome.badges)
            )
        }
    }

    func testDockProcessAbsenceProducesNoUsableWalkCache() {
        let reader = DockBadgeReader(dockPIDProvider: { nil })
        let previous = ["/Applications/Example.app": "example.app"]
        let outcome = reader.fullWalk(previousPathMap: previous, statusBundleIDs: ["example.app"])
        XCTAssertNil(outcome.cache)
        XCTAssertEqual(outcome.pathToBundleID, previous)
        XCTAssertTrue(outcome.badges.isEmpty)
    }
}

/// 실제 AX 읽기나 Dock 변경 없이 트리·속성별 응답을 지정하는 테스트 대역.
private final class BadgeAXFixture: @unchecked Sendable {
    static let dockPID: pid_t = 1_800_001
    static let listPID: pid_t = 1_800_002
    static let firstItemPID: pid_t = 1_800_003
    static let secondItemPID: pid_t = 1_800_004
    let firstBundleID = "example.first"
    let secondBundleID = "example.second"
    private let lock = NSLock()
    private var responses: [pid_t: [String: (AXError, CFTypeRef?)]] = [:]

    var bundleIDs: Set<String> { [firstBundleID, secondBundleID] }
    var pathMap: [String: String] {
        ["/Applications/First.app": firstBundleID, "/Applications/Second.app": secondBundleID]
    }
    var reader: DockBadgeReader {
        DockBadgeReader(
            dockPIDProvider: { Self.dockPID },
            attributeReader: { [self] element, attribute in
                var pid: pid_t = 0
                AXUIElementGetPid(element, &pid)
                lock.lock()
                defer { lock.unlock() }
                return responses[pid]?[attribute as String] ?? (.attributeUnsupported, nil)
            }
        )
    }

    init() {
        set(
            .success,
            value: [AXUIElementCreateApplication(Self.listPID)] as CFArray,
            for: Self.dockPID,
            attribute: kAXChildrenAttribute
        )
        set(
            .success,
            value: [AXUIElementCreateApplication(Self.firstItemPID), AXUIElementCreateApplication(Self.secondItemPID)]
                as CFArray,
            for: Self.listPID,
            attribute: kAXChildrenAttribute
        )
        set(
            .success,
            value: URL(fileURLWithPath: "/Applications/First.app") as CFURL,
            for: Self.firstItemPID,
            attribute: kAXURLAttribute
        )
        set(
            .success,
            value: URL(fileURLWithPath: "/Applications/Second.app") as CFURL,
            for: Self.secondItemPID,
            attribute: kAXURLAttribute
        )
        set(.success, value: "12" as CFString, for: Self.firstItemPID, attribute: "AXStatusLabel")
        set(.success, value: "•" as CFString, for: Self.secondItemPID, attribute: "AXStatusLabel")
    }

    func set(_ error: AXError, value: CFTypeRef?, for pid: pid_t, attribute: String) {
        lock.lock()
        defer { lock.unlock() }
        responses[pid, default: [:]][attribute] = (error, value)
    }
}

/// 백그라운드 읽기와 테스트 제어가 공유하는 상태를 잠금으로 보호.
private final class StubBadgeReader: DockBadgeReading, @unchecked Sendable {
    private let lock = NSLock()
    private var _fullWalkResult = DockBadgeWalkOutcome(badges: [:], cache: nil, pathToBundleID: [:])
    private var _targetedResult = DockBadgeTargetedOutcome.ok([:])
    private var _legacyResult: [String: String] = [:]
    private var _fullWalkBatches: [Set<String>] = []
    private var _targetedBatches: [[String]] = []
    private var _legacyCount = 0

    var fullWalkResult: DockBadgeWalkOutcome {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _fullWalkResult
        }
        set {
            lock.lock()
            _fullWalkResult = newValue
            lock.unlock()
        }
    }

    var targetedResult: DockBadgeTargetedOutcome {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _targetedResult
        }
        set {
            lock.lock()
            _targetedResult = newValue
            lock.unlock()
        }
    }

    var legacyResult: [String: String] {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _legacyResult
        }
        set {
            lock.lock()
            _legacyResult = newValue
            lock.unlock()
        }
    }

    var fullWalkCount: Int { fullWalkBatches.count }
    var fullWalkBatches: [Set<String>] {
        lock.lock()
        defer { lock.unlock() }
        return _fullWalkBatches
    }
    var targetedCount: Int { targetedBatches.count }
    var targetedBatches: [[String]] {
        lock.lock()
        defer { lock.unlock() }
        return _targetedBatches
    }
    var legacyCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _legacyCount
    }

    func setDockBadges(_ badges: [String: String], tileIDs: Set<String> = []) {
        let allTiles = tileIDs.union(badges.keys)
        let elements = Dictionary(uniqueKeysWithValues: allTiles.map { ($0, AXUIElementCreateApplication(1)) })
        fullWalkResult = DockBadgeWalkOutcome(
            badges: badges,
            cache: DockItemCache(dockPID: 1, elementsByBundleID: elements),
            pathToBundleID: [:]
        )
    }

    func readBadges() -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        _legacyCount += 1
        return _legacyResult
    }

    func fullWalk(previousPathMap: [String: String], statusBundleIDs: Set<String>) -> DockBadgeWalkOutcome {
        lock.lock()
        defer { lock.unlock() }
        _fullWalkBatches.append(statusBundleIDs)
        return DockBadgeWalkOutcome(
            badges: _fullWalkResult.badges.filter { statusBundleIDs.contains($0.key) },
            cache: _fullWalkResult.cache,
            pathToBundleID: _fullWalkResult.pathToBundleID
        )
    }

    func targetedRead(
        cache: DockItemCache,
        bundleIDs: [String],
        previousBadges: [String: String]
    ) -> DockBadgeTargetedOutcome {
        lock.lock()
        defer { lock.unlock() }
        _targetedBatches.append(bundleIDs)
        switch _targetedResult {
        case .ok(let badges): return .ok(badges.filter { bundleIDs.contains($0.key) })
        case .cacheInvalid: return .cacheInvalid
        }
    }
}

private final class BadgeUptimeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: TimeInterval

    init(value: TimeInterval) {
        self.storage = value
    }

    var value: TimeInterval {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }
}
