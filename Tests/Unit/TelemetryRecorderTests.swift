import Foundation
import XCTest

@testable import Taskbar

/// 별도 설정 도메인과 수동 시계·전송 대역으로 동의 및 일일 집계 경계 검증.
@MainActor
final class TelemetryRecorderTests: XCTestCase {
    func testReleaseChannelUsesPackagedValueAndSupportsOlderBundles() {
        let version = "CFBundleShortVersionString"
        let channel = "TaskbarReleaseChannel"
        XCTAssertEqual(TelemetryRecorder.releaseBuildChannel(from: [version: "1.0.0", channel: "beta"]), "beta")
        XCTAssertEqual(TelemetryRecorder.releaseBuildChannel(from: [version: "1.0.0", channel: "stable"]), "stable")
        XCTAssertEqual(TelemetryRecorder.releaseBuildChannel(from: [version: "1.0.0-beta.1"]), "beta")
        XCTAssertEqual(TelemetryRecorder.releaseBuildChannel(from: [version: "1.0.0"]), "stable")
    }

    func testDefaultOffNeverCollectsSettingsCreatesAnIDOrSends() {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.start()
        recorder.record(.permissionLost)
        TaskbarDiagnostics.record(.nativeDockApplyFailed)
        fixture.advance(days: 1)
        recorder.tick()
        recorder.stop()

        XCTAssertFalse(recorder.isEnabled)
        XCTAssertEqual(fixture.snapshotReads, 0)
        XCTAssertTrue(fixture.transport.requests.isEmpty)
        XCTAssertNil(fixture.defaults.object(forKey: "installID"))
        XCTAssertNil(fixture.defaults.object(forKey: "pendingDiagnostics.v1"))
        XCTAssertFalse(fixture.localLogging.contains(true))
    }

    func testUnavailableTransportDoesNotCollectEvenWithPreviouslySavedConsent() {
        for savedConsent in [false, true] {
            let fixture = fixture(configured: false)
            fixture.defaults.set(savedConsent, forKey: "diagnosticSharingEnabled")
            let recorder = fixture.makeRecorder()
            recorder.start()
            recorder.setEnabled(true)
            recorder.record(.permissionLost)
            TaskbarDiagnostics.record(.nativeDockApplyFailed)
            fixture.advance(days: 1)
            recorder.tick()
            recorder.stop()

            XCTAssertFalse(recorder.isAvailable)
            XCTAssertEqual(recorder.isEnabled, savedConsent)
            XCTAssertEqual(fixture.snapshotReads, 0)
            XCTAssertTrue(fixture.transport.requests.isEmpty)
            XCTAssertNil(fixture.defaults.object(forKey: "installID"))
        }
    }

    func testDailySummaryIncludesEveryOccurrenceBeyondTheImmediateLimit() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        fixture.transport.acceptAll()
        let firstDay = try XCTUnwrap(fixture.transport.events.first?.day)

        XCTAssertEqual(TelemetryDiagnostic.allCases.count, 13)
        for diagnostic in TelemetryDiagnostic.allCases {
            for _ in 0..<3 { recorder.record(diagnostic) }
        }
        fixture.transport.acceptAll()
        recorder.tick()
        XCTAssertEqual(fixture.transport.events.filter { $0.kind == .dailyActive }.count, 1)
        XCTAssertEqual(fixture.transport.events.filter { $0.kind == .diagnostic }.count, 10)
        XCTAssertEqual(fixture.snapshotReads, 1)

        fixture.advance(days: 1)
        recorder.tick()
        fixture.transport.acceptAll()
        let summaries = fixture.transport.events.filter { $0.kind == .diagnosticDaily }
        XCTAssertEqual(Set(summaries.compactMap(\.diagnostic)), Set(TelemetryDiagnostic.allCases))
        XCTAssertEqual(summaries.count, 13)
        XCTAssertTrue(summaries.allSatisfy { $0.count == 3 && $0.day == firstDay && $0.settings == nil })
        // 일일 횟수에는 즉시 보고한 10건도 포함. 두 종류를 합산할 수 없는 계약 검증.
        XCTAssertEqual(summaries.reduce(0) { $0 + $1.count }, 39)
        let active = fixture.transport.events.filter { $0.kind == .dailyActive }
        XCTAssertEqual(active.count, 2)
        XCTAssertNotEqual(active[0].day, active[1].day)
        XCTAssertEqual(fixture.snapshotReads, 2)

        recorder.record(.phantomHealed)
        fixture.transport.acceptAll()
        XCTAssertEqual(fixture.transport.events.filter { $0.kind == .diagnostic }.count, 11)
    }

    func testRestartKeepsTheSameDayDeduplicationAndAllDiagnosticCounts() throws {
        let fixture = fixture()
        let first = fixture.makeRecorder()
        first.start()
        first.setEnabled(true)
        for _ in 0..<3 { first.record(.permissionLost) }
        fixture.transport.acceptAll()
        first.stop()
        let beforeRestart = fixture.transport.requests.count

        let second = fixture.makeRecorder()
        second.start()
        second.tick()
        for _ in 0..<2 { second.record(.permissionLost) }
        XCTAssertTrue(second.isEnabled)
        XCTAssertEqual(fixture.transport.requests.count, beforeRestart)
        XCTAssertEqual(fixture.snapshotReads, 1)
        second.record(.permissionRestored)
        fixture.transport.acceptAll()
        fixture.advance(days: 1)
        second.tick()
        fixture.transport.acceptAll()

        let summaries = fixture.transport.events.filter { $0.kind == .diagnosticDaily }
        XCTAssertEqual(summaries.first { $0.diagnostic == .permissionLost }?.count, 5)
        XCTAssertEqual(summaries.first { $0.diagnostic == .permissionRestored }?.count, 1)
        XCTAssertEqual(fixture.transport.events.filter { $0.kind == .dailyActive }.count, 2)
        XCTAssertEqual(Set(fixture.transport.events.map(\.distinctID)).count, 1)
    }

    func testOptOutDiscardsPendingDataAndIgnoresOldCompletionAfterNewConsent() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        recorder.record(.permissionLost)
        let old = try XCTUnwrap(fixture.transport.requests.first)
        XCTAssertNotNil(fixture.defaults.data(forKey: "pendingDiagnostics.v1"))

        recorder.setEnabled(false)
        XCTAssertNil(fixture.defaults.object(forKey: "pendingDiagnostics.v1"))
        XCTAssertFalse(fixture.transport.isEnabled)
        XCTAssertEqual(fixture.transport.cancellations, 1)
        XCTAssertEqual(fixture.localLogging.last, false)
        recorder.record(.permissionLost)
        TaskbarDiagnostics.record(.nativeDockApplyFailed)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 1)

        recorder.setEnabled(true)
        let renewed = try XCTUnwrap(fixture.transport.requests.last)
        XCTAssertNotEqual(old.events[0].id, renewed.events[0].id)
        fixture.transport.complete(0, with: .completed(accepted: [old.events[0].id], retry: []))
        XCTAssertEqual(fixture.transport.requests.count, 2)
        fixture.transport.acceptAll()
        fixture.advance(days: 1)
        recorder.tick()
        fixture.transport.acceptAll()
        XCTAssertTrue(fixture.transport.events.allSatisfy { $0.kind == .dailyActive })
    }

    func testQueuedObserverFromRevokedConsentCannotEnterTheNewConsent() async {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        fixture.transport.acceptAll()
        let queued = DispatchSemaphore(value: 0)

        // 메인 실행을 잠시 유지해 이전 동의의 백그라운드 사건이 전달 대기하도록 구성.
        DispatchQueue.global().async {
            TaskbarDiagnostics.record(.permissionLost)
            queued.signal()
        }
        XCTAssertEqual(queued.wait(timeout: .now() + 2), .success)
        recorder.setEnabled(false)
        recorder.setEnabled(true)
        fixture.transport.acceptAll()
        let drained = expectation(description: "Main queue processes the previously queued diagnostic")
        DispatchQueue.main.async { drained.fulfill() }
        await fulfillment(of: [drained], timeout: 2)
        await Task.yield()

        fixture.advance(days: 1)
        recorder.tick()
        fixture.transport.acceptAll()
        XCTAssertTrue(fixture.transport.events.allSatisfy { $0.kind == .dailyActive })
        // 새 동의의 동기 발생은 같은 호출 안에서 즉시 수집.
        TaskbarDiagnostics.record(.permissionRestored)
        fixture.transport.acceptAll()
        XCTAssertEqual(fixture.transport.events.last?.diagnostic, .permissionRestored)
    }

    func testStopPreservesPendingWorkButRejectsLateCompletionUntilRestart() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        let original = try XCTUnwrap(fixture.transport.requests.first)
        recorder.stop()
        let saved = fixture.defaults.data(forKey: "pendingDiagnostics.v1")
        fixture.transport.complete(0, with: .completed(accepted: [original.events[0].id], retry: []))
        recorder.record(.permissionLost)
        recorder.tick()
        XCTAssertEqual(fixture.defaults.data(forKey: "pendingDiagnostics.v1"), saved)
        XCTAssertEqual(fixture.transport.requests.count, 1)
        XCTAssertTrue(recorder.isEnabled)

        fixture.now.addTimeInterval(7)
        recorder.start()
        let resumed = try XCTUnwrap(fixture.transport.requests.last)
        XCTAssertEqual(fixture.transport.requests.count, 2)
        XCTAssertEqual(resumed.events, original.events)
        XCTAssertEqual(resumed.requestID, original.requestID)
        XCTAssertEqual(resumed.createdAt, original.createdAt)
        XCTAssertEqual(resumed.attempt, 2)
        XCTAssertEqual(fixture.snapshotReads, 1)
        fixture.transport.acceptAll()
    }

    func testPendingRequestMetadataAndAttemptSurviveANewRecorder() throws {
        let fixture = fixture()
        let first = fixture.makeRecorder()
        first.start()
        first.setEnabled(true)
        let original = try XCTUnwrap(fixture.transport.requests.first)
        first.stop()
        fixture.now.addTimeInterval(120)

        let restarted = fixture.makeRecorder()
        restarted.start()
        let restored = try XCTUnwrap(fixture.transport.requests.last)
        XCTAssertEqual(fixture.transport.requests.count, 2)
        XCTAssertEqual(restored.events, original.events)
        XCTAssertEqual(restored.requestID, original.requestID)
        XCTAssertEqual(restored.createdAt, original.createdAt)
        XCTAssertEqual(restored.attempt, 2)
        XCTAssertEqual(fixture.snapshotReads, 1)
        fixture.transport.acceptAll()
    }

    func testRetryKeepsIdentifiersAndTimestampAndStopsAfterThreeAttempts() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        let original = try XCTUnwrap(fixture.transport.requests.first)
        fixture.transport.complete(0, with: .retry())

        fixture.now.addTimeInterval(59)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 1)
        fixture.now.addTimeInterval(1)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 2)
        fixture.transport.complete(1, with: .retry())
        fixture.now.addTimeInterval(299)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 2)
        fixture.now.addTimeInterval(1)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.map(\.attempt), [1, 2, 3])
        XCTAssertTrue(
            fixture.transport.requests.allSatisfy {
                $0.requestID == original.requestID && $0.events == original.events && $0.createdAt == original.createdAt
            }
        )

        fixture.transport.complete(2, with: .retry())
        fixture.now.addTimeInterval(600)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 3)
        XCTAssertTrue(try pending(in: fixture).isEmpty)
    }

    func testRetryAfterCanDelayButCannotShortenTheLocalBackoff() {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        fixture.transport.complete(0, with: .retry(after: 600))
        fixture.now.addTimeInterval(599)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 1)
        fixture.now.addTimeInterval(1)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 2)
        fixture.transport.complete(1, with: .retry(after: 1))
        fixture.now.addTimeInterval(299)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 2)
        fixture.now.addTimeInterval(1)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.map(\.attempt), [1, 2, 3])
    }

    func testWaitingRetryDoesNotBlockNewDiagnosticsAndAcceptedResultWins() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        let original = try XCTUnwrap(fixture.transport.requests.first)
        let id = original.events[0].id
        fixture.transport.complete(0, with: .completed(accepted: [], retry: [id]))
        recorder.record(.permissionLost)
        XCTAssertEqual(fixture.transport.requests.count, 2)
        XCTAssertEqual(fixture.transport.requests.last?.events.first?.diagnostic, .permissionLost)
        fixture.transport.acceptAll()

        fixture.now.addTimeInterval(60)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.last?.events, original.events)
        fixture.transport.complete(2, with: .completed(accepted: [id], retry: [id]))
        fixture.now.addTimeInterval(600)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 3)
        XCTAssertTrue(try pending(in: fixture).isEmpty)
    }

    func testPerEventRetryPreservesTheServerRetryAfterDelay() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        let original = try XCTUnwrap(fixture.transport.requests.first)
        fixture.transport.complete(
            0,
            with: .completed(accepted: [], retry: [original.events[0].id], retryAfter: 600)
        )
        fixture.now.addTimeInterval(599)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 1)
        fixture.now.addTimeInterval(1)
        recorder.tick()
        let retried = try XCTUnwrap(fixture.transport.requests.last)
        XCTAssertEqual(fixture.transport.requests.count, 2)
        XCTAssertEqual(retried.events, original.events)
        XCTAssertEqual(retried.requestID, original.requestID)
        XCTAssertEqual(retried.createdAt, original.createdAt)
    }

    func testRejectedDeliveryIsDiscardedWithoutRetry() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        fixture.transport.complete(0, with: .rejected)
        fixture.now.addTimeInterval(600)
        recorder.tick()
        XCTAssertEqual(fixture.transport.requests.count, 1)
        XCTAssertTrue(try pending(in: fixture).isEmpty)
    }

    func testSevenDayRetentionIncludesTheBoundaryAndDropsOlderEvents() throws {
        for extraSecond: TimeInterval in [0, 1] {
            let fixture = fixture()
            let first = fixture.makeRecorder()
            first.start()
            first.setEnabled(true)
            first.record(.permissionLost)
            let oldID = try XCTUnwrap(fixture.transport.events.first?.id)
            first.stop()
            fixture.now.addTimeInterval(7 * 24 * 60 * 60 + extraSecond)
            let restarted = fixture.makeRecorder()
            restarted.start()
            fixture.transport.acceptAll()
            let deliveredAfterRestart = Array(fixture.transport.events.dropFirst())
            if extraSecond == 0 {
                XCTAssertTrue(deliveredAfterRestart.contains { $0.id == oldID })
                XCTAssertTrue(deliveredAfterRestart.contains { $0.kind == .diagnosticDaily })
            } else {
                XCTAssertFalse(deliveredAfterRestart.contains { $0.id == oldID })
                XCTAssertTrue(deliveredAfterRestart.allSatisfy { $0.kind == .dailyActive })
            }
            restarted.stop()
        }
    }

    func testLongOfflineQueueStaysBoundedAndKeepsItsInFlightEvent() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder()
        recorder.start()
        recorder.setEnabled(true)
        let inFlightID = try XCTUnwrap(fixture.transport.events.first?.id)
        for _ in 0..<5 {
            for diagnostic in TelemetryDiagnostic.allCases { recorder.record(diagnostic) }
            fixture.advance(days: 1)
            recorder.tick()
            XCTAssertLessThanOrEqual(try pending(in: fixture).count, 64)
        }
        let stored = try pending(in: fixture)
        XCTAssertEqual(stored.count, 64)
        XCTAssertTrue(
            stored.contains {
                ($0["event"] as? [String: Any])?["id"] as? String == inFlightID.uuidString
            }
        )
        fixture.transport.acceptAll()
        XCTAssertEqual(fixture.transport.requests.count, 64)
        XCTAssertEqual(Set(fixture.transport.events.map(\.id)).count, 64)
        XCTAssertTrue(try pending(in: fixture).isEmpty)
    }

    func testSavedEventsMoreThanOneDayInTheFutureAreDropped() throws {
        for extraSecond: TimeInterval in [0, 1] {
            let fixture = fixture()
            let first = fixture.makeRecorder()
            first.start()
            first.setEnabled(true)
            first.stop()
            try editState(in: fixture) { state in
                var queue = try XCTUnwrap(state["pending"] as? [[String: Any]])
                var event = try XCTUnwrap(queue[0]["event"] as? [String: Any])
                event["timestamp"] =
                    fixture.now.addingTimeInterval(24 * 60 * 60 + extraSecond)
                    .timeIntervalSinceReferenceDate
                queue[0]["event"] = event
                state["pending"] = queue
            }
            let restarted = fixture.makeRecorder()
            restarted.start()
            XCTAssertEqual(fixture.transport.requests.count, extraSecond == 0 ? 2 : 1)
            restarted.stop()
        }
    }

    func testSavedUnknownFieldsAndSettingsCannotLeakIntoThePayload() throws {
        let fixture = fixture()
        let first = fixture.makeRecorder()
        first.start()
        first.setEnabled(true)
        first.stop()
        let marker = "/Users/private/secret-document-title"
        try editState(in: fixture) { state in
            var queue = try XCTUnwrap(state["pending"] as? [[String: Any]])
            var event = try XCTUnwrap(queue[0]["event"] as? [String: Any])
            var settings = try XCTUnwrap(event["settings"] as? [String: Any])
            for key in ["desktopScope", "screenMode", "startMenuStyle", "windowTitle", "appName", "path"] {
                settings[key] = marker
            }
            event["settings"] = settings
            event["appVersion"] = marker
            event["buildChannel"] = marker
            event["errorDescription"] = marker
            event["bundleID"] = marker
            queue[0]["event"] = event
            state["pending"] = queue
            state["privatePath"] = marker
        }
        let restarted = fixture.makeRecorder()
        restarted.start()
        let event = try XCTUnwrap(fixture.transport.events.last)
        let payload = event.payload
        let properties = try XCTUnwrap(payload["properties"] as? [String: Any])
        XCTAssertEqual(Set(payload.keys), ["uuid", "event", "distinct_id", "timestamp", "options", "properties"])
        XCTAssertEqual(
            Set(properties.keys),
            [
                "app", "schema_version", "app_version", "os_major_version", "build_channel", "day", "$geoip_disable",
                "auto_hide", "window_lift", "general_window_lift", "group_tasks_by_app",
                "desktop_scope", "screen_mode", "start_menu_style",
            ]
        )
        for key in ["app_version", "build_channel", "desktop_scope", "screen_mode", "start_menu_style"] {
            XCTAssertEqual(properties[key] as? String, "unknown", key)
        }
        XCTAssertEqual(properties["$geoip_disable"] as? Bool, true)
        XCTAssertEqual((payload["options"] as? [String: Bool])?["process_person_profile"], false)
        let text = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        XCTAssertFalse(text.contains(marker))
    }

    func testInvalidSavedDistinctIDIsDroppedAndInvalidInstallIDIsReplaced() throws {
        let fixture = fixture()
        let first = fixture.makeRecorder()
        first.start()
        first.setEnabled(true)
        first.stop()
        try editState(in: fixture) { state in
            var queue = try XCTUnwrap(state["pending"] as? [[String: Any]])
            var event = try XCTUnwrap(queue[0]["event"] as? [String: Any])
            event["distinctID"] = "taskbar:user@example.com"
            queue[0]["event"] = event
            state["pending"] = queue
        }
        fixture.defaults.set("/Users/private/name", forKey: "installID")
        let restarted = fixture.makeRecorder()
        restarted.start()
        XCTAssertEqual(fixture.transport.requests.count, 1)
        restarted.record(.permissionLost)
        let event = try XCTUnwrap(fixture.transport.events.last)
        XCTAssertEqual(fixture.transport.requests.count, 2)
        XCTAssertTrue(event.distinctID.hasPrefix("taskbar:"))
        XCTAssertNotNil(UUID(uuidString: String(event.distinctID.dropFirst(8))))
        XCTAssertNotNil(UUID(uuidString: try XCTUnwrap(fixture.defaults.string(forKey: "installID"))))
    }

    func testTamperedCountsSaturateWithoutOverflowAndNegativeAttemptsNeverSend() throws {
        let fixture = fixture()
        let first = fixture.makeRecorder()
        first.start()
        first.setEnabled(true)
        first.record(.permissionLost)
        first.stop()
        try editState(in: fixture) { state in
            var bucket = try XCTUnwrap(state["bucket"] as? [String: Any])
            bucket["counts"] = [TelemetryDiagnostic.permissionLost.rawValue, Int.max]
            state["bucket"] = bucket
            state["immediateCount"] = Int.max
            var queue = try XCTUnwrap(state["pending"] as? [[String: Any]])
            for index in queue.indices { queue[index]["attempts"] = -2 }
            state["pending"] = queue
        }
        let restarted = fixture.makeRecorder()
        restarted.start()
        XCTAssertEqual(fixture.transport.requests.count, 1)
        restarted.record(.permissionLost)
        restarted.record(.nativeDockApplyFailed)
        XCTAssertEqual(fixture.transport.requests.count, 1)
        fixture.advance(days: 1)
        restarted.tick()
        fixture.transport.acceptAll()

        let summaries = fixture.transport.events.filter { $0.kind == .diagnosticDaily }
        XCTAssertEqual(summaries.first { $0.diagnostic == .permissionLost }?.count, 1_000_000)
        XCTAssertEqual(summaries.first { $0.diagnostic == .nativeDockApplyFailed }?.count, 1)
        XCTAssertTrue(fixture.transport.requests.allSatisfy { (1...3).contains($0.attempt) })
    }

    func testNegativeSavedImmediateCountCannotBypassTheDailyLimit() throws {
        let fixture = fixture()
        let first = fixture.makeRecorder()
        first.start()
        first.setEnabled(true)
        fixture.transport.acceptAll()
        first.stop()
        try editState(in: fixture) { $0["immediateCount"] = -100 }
        let restarted = fixture.makeRecorder()
        restarted.start()
        for diagnostic in TelemetryDiagnostic.allCases { restarted.record(diagnostic) }
        fixture.transport.acceptAll()
        XCTAssertEqual(fixture.transport.events.filter { $0.kind == .diagnostic }.count, 10)
    }

    func testUnknownEventKindAndOversizedSavedStateAreResetBeforeCollection() throws {
        for oversized in [false, true] {
            let fixture = fixture()
            let first = fixture.makeRecorder()
            first.start()
            first.setEnabled(true)
            first.stop()
            try editState(in: fixture) { state in
                if oversized {
                    state["untrusted"] = String(repeating: "x", count: 256 * 1024)
                } else {
                    var queue = try XCTUnwrap(state["pending"] as? [[String: Any]])
                    var event = try XCTUnwrap(queue[0]["event"] as? [String: Any])
                    event["kind"] = "private_window_title"
                    queue[0]["event"] = event
                    state["pending"] = queue
                }
            }
            let restarted = fixture.makeRecorder()
            restarted.start()
            XCTAssertEqual(fixture.transport.requests.count, 2)
            XCTAssertEqual(fixture.transport.events.last?.kind, .dailyActive)
            XCTAssertEqual(fixture.snapshotReads, 2)
            restarted.stop()
        }
    }

    func testDiagnosticPayloadUsesOnlyTheAllowlistedEnumAndSafeMetadata() throws {
        let fixture = fixture()
        let recorder = fixture.makeRecorder(appVersion: "2.3.4-beta.1")
        recorder.start()
        recorder.setEnabled(true)
        fixture.transport.acceptAll()
        recorder.record(.windowLiftReverted)
        let event = try XCTUnwrap(fixture.transport.events.last)
        let properties = try XCTUnwrap(event.payload["properties"] as? [String: Any])
        XCTAssertEqual(properties["app_version"] as? String, "2.3.4-beta.1")
        XCTAssertEqual(properties["diagnostic"] as? String, "window_lift_reverted")
        XCTAssertEqual(properties["result"] as? String, "interrupted")
        XCTAssertEqual(properties["count"] as? Int, 1)
        XCTAssertEqual(
            Set(properties.keys),
            [
                "app", "schema_version", "app_version", "os_major_version", "build_channel", "day",
                "$geoip_disable", "diagnostic", "result", "count",
            ]
        )
    }

    private func fixture(configured: Bool = true) -> RecorderFixture {
        let fixture = RecorderFixture(configured: configured)
        addTeardownBlock { await fixture.cleanUp() }
        return fixture
    }

    private func pending(in fixture: RecorderFixture) throws -> [[String: Any]] {
        let data = try XCTUnwrap(fixture.defaults.data(forKey: "pendingDiagnostics.v1"))
        let state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        return try XCTUnwrap(state["pending"] as? [[String: Any]])
    }

    /// 실제 저장 결과만 변형해 비공개 State 구현을 테스트에 복제하지 않고 손상 입력 재현.
    private func editState(
        in fixture: RecorderFixture,
        _ edit: (inout [String: Any]) throws -> Void
    ) throws {
        let data = try XCTUnwrap(fixture.defaults.data(forKey: "pendingDiagnostics.v1"))
        var state = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        try edit(&state)
        fixture.defaults.set(try JSONSerialization.data(withJSONObject: state), forKey: "pendingDiagnostics.v1")
    }
}

@MainActor
private final class RecorderFixture {
    let suite = "TelemetryRecorderTests." + UUID().uuidString
    let defaults: UserDefaults
    let transport: RecorderTransport
    var now = Date(timeIntervalSince1970: 1_800_000_000)
    var snapshotReads = 0
    var localLogging: [Bool] = []
    private var recorders: [TelemetryRecorder] = []

    init(configured: Bool) {
        defaults = UserDefaults(suiteName: suite)!
        transport = RecorderTransport(isConfigured: configured)
    }

    func makeRecorder(appVersion: String = "0.1.0") -> TelemetryRecorder {
        let recorder = TelemetryRecorder(
            defaults: defaults,
            transport: transport,
            snapshot: { [unowned self] in
                snapshotReads += 1
                return TelemetrySettingsSnapshot(
                    autoHide: true,
                    windowLift: false,
                    generalWindowLift: false,
                    groupTasksByApp: true,
                    desktopScope: "currentDesktop",
                    screenMode: "allScreensPerDisplay",
                    startMenuStyle: "windows11"
                )
            },
            setLocalLogging: { [unowned self] in localLogging.append($0) },
            now: { [unowned self] in now },
            appVersion: appVersion,
            osMajorVersion: 15,
            buildChannel: "development",
            schedulesHeartbeat: false
        )
        recorders.append(recorder)
        return recorder
    }

    func advance(days: Int) {
        now = Calendar.current.date(byAdding: .day, value: days, to: now)!
    }

    func cleanUp() {
        for recorder in recorders { recorder.stop() }
        recorders.removeAll()
        defaults.removePersistentDomain(forName: suite)
    }
}

/// 철회 후에도 완료 콜백을 보관해 전송 취소를 무시하는 늦은 응답 재현.
@MainActor
private final class RecorderTransport: TelemetryTransport {
    struct Request {
        let events: [TelemetryEvent]
        let requestID: UUID
        let attempt: Int
        let createdAt: Date
        let completion: @MainActor (TelemetryDelivery) -> Void
    }

    let isConfigured: Bool
    private(set) var isEnabled = false
    private(set) var cancellations = 0
    private(set) var requests: [Request] = []
    private var completed: Set<Int> = []

    var events: [TelemetryEvent] { requests.flatMap(\.events) }

    init(isConfigured: Bool) { self.isConfigured = isConfigured }

    func setEnabled(_ enabled: Bool) {
        if isEnabled && !enabled { cancellations += 1 }
        isEnabled = enabled
    }

    func send(
        _ events: [TelemetryEvent],
        requestID: UUID,
        attempt: Int,
        createdAt: Date,
        completion: @escaping @MainActor (TelemetryDelivery) -> Void
    ) {
        XCTAssertTrue(isEnabled)
        requests.append(
            Request(
                events: events,
                requestID: requestID,
                attempt: attempt,
                createdAt: createdAt,
                completion: completion
            )
        )
    }

    func complete(_ index: Int, with result: TelemetryDelivery) {
        completed.insert(index)
        let completion = requests[index].completion
        completion(result)
    }

    func acceptAll() {
        while let index = requests.indices.first(where: { !completed.contains($0) }) {
            complete(index, with: .completed(accepted: Set(requests[index].events.map(\.id)), retry: []))
        }
    }
}
