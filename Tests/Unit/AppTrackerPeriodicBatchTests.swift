import ApplicationServices
import CoreGraphics
import XCTest

/// 주기적 배치 조회의 PID별 단일 실행·결과 반영 검증.
/// 이벤트 조회 중 배치 생략, 세대 변경 시 결과 폐기, unread 시 기존 작업 보존.
@MainActor
final class AppTrackerPeriodicBatchTests: XCTestCase {
    private let pidA: pid_t = 4242
    private let pidB: pid_t = 4343
    private let cgWindowA: CGWindowID = 77
    private let cgWindowB: CGWindowID = 88

    func testUnknownTerminationsAndLateAXEventsDoNotAccumulateReadState() {
        let tracker = AppTracker(onScreenWindowIDsProvider: { [] })
        for pid in 100_000..<101_000 {
            tracker.terminateForTesting(pid: pid_t(pid))
            tracker.minimizeForTesting(pid: pid_t(pid), cgWindowID: cgWindowA)
        }
        XCTAssertTrue(tracker.eventReadStatePIDsForTesting.isEmpty)
    }

    func testTerminationClearsPendingReadsAndRejectsLateResultForReusedPID() async {
        let reader = PeriodicBatchReader(
            resultsByPID: [pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Old process")])],
            blocksTimedReads: true
        )
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: { [snapshot = cgSnapshot()] in snapshot },
            onScreenWindowIDsProvider: { [] },
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.scheduleEventReadForTesting(pid: pidA, source: .windowCreated)
        tracker.scheduleEventReadForTesting(pid: pidA, source: .focusChanged)
        await waitUntil { reader.readCount == 1 }
        tracker.terminateForTesting(pid: pidA)
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        XCTAssertTrue(tracker.eventReadStatePIDsForTesting.isEmpty)
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA))

        // PID와 변경 세대가 같아도 제거한 요청의 결과는 새 프로세스에 반영 금지.
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        reader.releaseOne()
        await waitUntil(timeoutNanoseconds: 100_000_000, allowsTimeout: true) {
            tracker.fixtureAppForTesting(pid: self.pidA)?.windowsByID[self.cgWindowA]?.title == "Old process"
        }
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA]?.title, "Window")
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        tracker.scheduleEventReadForTesting(pid: pidA, source: .windowCreated)
        reader.releaseOne()
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA]?.title, "Old process")
        tracker.stop()
    }

    func testFinderTerminationRemovesEntryAndReadState() {
        let tracker = AppTracker(onScreenWindowIDsProvider: { [] })
        let finder = makeApp(pid: pidA, cgWindowID: cgWindowA, bundleID: "com.apple.finder")
        tracker.installFixtureForTesting(finder)
        tracker.rebuildSnapshotForTesting()
        XCTAssertFalse(tracker.snapshot.windows.isEmpty)
        tracker.terminateForTesting(pid: pidA)
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA))
        XCTAssertTrue(tracker.eventReadStatePIDsForTesting.isEmpty)
        XCTAssertTrue(tracker.snapshot.windows.isEmpty)
        XCTAssertTrue(tracker.snapshot.orderedWindowIDs.isEmpty)
    }

    func testPeriodicCleanupRemovesTerminatedFinderWithoutTerminationNotification() {
        let tracker = AppTracker(
            processProvider: BatchFixedProcessProvider(deadPIDs: [pidA]),
            onScreenWindowIDsProvider: { [] }
        )
        tracker.installFixtureForTesting(
            makeApp(pid: pidA, cgWindowID: cgWindowA, bundleID: FinderTaskbarPolicy.bundleID)
        )
        tracker.installFixtureForTesting(makeApp(pid: pidB, cgWindowID: cgWindowB))
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(Set(tracker.snapshot.windows.values.map(\.pid)), [pidA, pidB])

        XCTAssertTrue(tracker.removeTerminatedAppsForTesting())
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA))
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pidB))
        XCTAssertEqual(tracker.eventReadStatePIDsForTesting, [pidB])
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(Set(tracker.snapshot.windows.values.map(\.pid)), [pidB])
        XCTAssertFalse(tracker.removeTerminatedAppsForTesting())
    }

    func testPeriodicCleanupPreservesRunningFinderWithoutWindows() {
        let tracker = AppTracker(processProvider: BatchFixedProcessProvider())
        var finder = makeApp(pid: pidA, cgWindowID: cgWindowA, bundleID: FinderTaskbarPolicy.bundleID)
        finder.windowsByID = [:]
        finder.windowOrder = []
        tracker.installFixtureForTesting(finder)

        XCTAssertFalse(tracker.removeTerminatedAppsForTesting())
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pidA))
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowOrder, [])
    }

    func testBatchReadsEachTrackedPidOnceAndAppliesResult() async {
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Renamed A")]),
            pidB: .success([makeSnapshot(pid: pidB, cgWindowID: cgWindowB, title: "Renamed B")]),
        ])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.installFixtureForTesting(makeApp(pid: pidB, cgWindowID: cgWindowB))

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        XCTAssertTrue(tracker.hasPendingEventReadForTesting(pid: pidA))
        XCTAssertTrue(tracker.hasPendingEventReadForTesting(pid: pidB))

        await waitUntil {
            !tracker.hasPendingEventReadForTesting(pid: self.pidA)
                && !tracker.hasPendingEventReadForTesting(pid: self.pidB)
        }

        XCTAssertEqual(reader.readCount, 2)
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA]?.title, "Renamed A")
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidB)?.windowsByID[cgWindowB]?.title, "Renamed B")
    }

    func testInFlightEventReadSuppressesPeriodicBatchForThatPid() async {
        let snapshot = cgSnapshot()
        let reader = PeriodicBatchReader(
            resultsByPID: [pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window")])],
            blocksTimedReads: true
        )
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: { snapshot },
            onScreenWindowIDsProvider: { snapshot.onScreenWindowIDs },
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))

        tracker.scheduleEventReadForTesting(pid: pidA, source: .windowCreated)
        XCTAssertTrue(tracker.hasPendingEventReadForTesting(pid: pidA))

        // 이벤트 조회 중인 PID는 이번 배치에서 제외해 중복 예약 방지.
        tracker.runPeriodicBatchForTesting(cgSnapshot: snapshot)

        reader.releaseOne()
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        // 동일 PID에는 이벤트 조회 한 번만 실행.
        XCTAssertEqual(reader.readCount, 1)
    }

    func testGenerationBumpMidFlightDiscardsBatchLanding() async {
        let provider = BatchMutableProcessProvider()
        let reader = PeriodicBatchReader(
            resultsByPID: [pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Renamed A")])],
            blocksTimedReads: true
        )
        let tracker = AppTracker(
            reader: reader,
            processProvider: provider,
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        // 조회를 멈춘 상태에서 프로세스 세대를 바꿔 PID 재사용 뒤 결과 반영 차단 확인.
        provider.advanceGeneration()
        reader.releaseOne()
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }

        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA]?.title, "Window")
    }

    func testUnreadBatchRoundLeavesSeatStateUntouched() async {
        let absence = Date(timeIntervalSince1970: 10)
        let reader = PeriodicBatchReader(resultsByPID: [pidA: .unread(.cannotComplete)])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        var app = makeApp(pid: pidA, cgWindowID: cgWindowA)
        app.windowsByID[cgWindowA]?.isMinimized = true
        app.windowsByID[cgWindowA]?.minAbsentSince = absence
        app.shadowTabCgIDs = [91, 92]
        tracker.installFixtureForTesting(app)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }

        let after = tracker.fixtureAppForTesting(pid: pidA)
        XCTAssertEqual(after?.windowOrder, [cgWindowA])
        XCTAssertEqual(after?.windowsByID[cgWindowA]?.title, "Window")
        XCTAssertEqual(after?.windowsByID[cgWindowA]?.minAbsentSince, absence)
        XCTAssertEqual(after?.shadowTabCgIDs, [91, 92])
        XCTAssertEqual(reader.readCount, 1)
    }

    // MARK: - 주기적 창 조회를 건너뛰는 조건

    func testQuiescentPidIsSkippedOnSecondBatch() async {
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window")])
        ])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 1)

        // 이벤트·CG 목록·이전 결과가 모두 같으면 조회와 pending 등록 모두 생략.
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        // 추가 조회가 발생하지 않는지 짧게 기다린 뒤 확인.
        await waitUntil(timeoutNanoseconds: 300_000_000, allowsTimeout: true) { reader.readCount > 1 }
        XCTAssertEqual(reader.readCount, 1)
    }

    func testMinimizeEventReopensGate() async {
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window")])
        ])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: { [snapshot = cgSnapshot()] in snapshot },
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        XCTAssertEqual(reader.readCount, 1)

        // AX 최소화 이벤트 이후에는 상태를 다시 읽도록 조회 허용.
        tracker.minimizeForTesting(pid: pidA, cgWindowID: cgWindowA)
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 2)
    }

    func testCGSetChangeReopensGate() async {
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window")])
        ])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        XCTAssertEqual(reader.readCount, 1)

        // 해당 PID의 CG layer-0 창 목록이 늘어나면 전체 조회 재개.
        let grown = AppTrackerCGWindowSnapshot(
            allWindowIDs: [cgWindowA, cgWindowB, 99],
            onScreenWindowIDs: [cgWindowA, cgWindowB, 99],
            windowIDsByPID: [pidA: [cgWindowA, 99], pidB: [cgWindowB]],
            alphaByWindowID: [:]
        )
        tracker.runPeriodicBatchForTesting(cgSnapshot: grown)
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 2)
    }

    func testAbsenceClockKeepsReadingEveryBatch() async {
        // 부재 판정 중인 PID는 증거 수집 간격을 유지하도록 매번 조회.
        let reader = PeriodicBatchReader(resultsByPID: [pidA: .success([])])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        var app = makeApp(pid: pidA, cgWindowID: cgWindowA)
        app.windowsByID[cgWindowA]?.isMinimized = true
        app.windowsByID[cgWindowA]?.isFocused = false
        app.windowsByID[cgWindowA]?.minAbsentSince = Date(timeIntervalSince1970: 10)
        app.windowsByID[cgWindowA]?.absenceEpisodeID = UUID()
        tracker.installFixtureForTesting(app)
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 1)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 2)
    }

    func testRefreshDueForcesReadAfterMaxSkipInterval() async {
        let uptime = UptimeBox(value: 1000)
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window")])
        ])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true,
            uptimeProvider: { uptime.value }
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        XCTAssertEqual(reader.readCount, 1)

        // 단조 시계 기준 30초의 최대 생략 간격을 넘으면 전체 조회 재개.
        uptime.value = 1031
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 2)
    }

    func testUnreadRoundIsAlwaysRetried() async {
        let reader = PeriodicBatchReader(resultsByPID: [pidA: .unread(.cannotComplete)])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 2)
    }

    // MARK: - 전면 앱 조회 결과 재사용

    func testFrontmostCacheDrivesActiveHighlightWithoutWorkspaceQuery() {
        let tracker = AppTracker(
            reader: PeriodicBatchReader(resultsByPID: [:]),
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))

        // 실제 전경 앱 대신 주입한 PID 캐시로 활성 강조 결정.
        tracker.setFrontmostPIDForTesting(pidA)
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindowA)")]?.status, .active)

        // 전경 PID가 바뀌면 기존 작업의 활성 강조 즉시 해제.
        tracker.setFrontmostPIDForTesting(pidB)
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindowA)")]?.status, .inactive)
    }

    func testFrontmostCacheKillSwitchIgnoresCachedValue() {
        let tracker = AppTracker(
            reader: PeriodicBatchReader(resultsByPID: [:]),
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true,
            frontmostCacheEnabled: false
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))

        // 캐시 기능을 끄면 NSWorkspace의 실제 전경 앱을 사용하므로 가짜 PID는 활성화되지 않음.
        tracker.setFrontmostPIDForTesting(pidA)
        tracker.rebuildSnapshotForTesting()
        XCTAssertEqual(tracker.snapshot.windows[WindowID(rawValue: "cgw-\(cgWindowA)")]?.status, .inactive)
    }

    // MARK: - Core Graphics 창 목록 재사용

    private func makeCountingTracker(
        reuseEnabled: Bool = true,
        probeBox: ProbeBox,
        counters: CGCallCounters,
        uptime: UptimeBox? = nil
    ) -> AppTracker {
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window")])
        ])
        let snapshot = cgSnapshot()
        let box = uptime
        return AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: {
                counters.noteCapture()
                return snapshot
            },
            onScreenWindowIDsProvider: {
                counters.noteProbe()
                return probeBox.value
            },
            eventAXAsyncEnabled: true,
            cgSnapshotReuseEnabled: reuseEnabled,
            uptimeProvider: { box?.value ?? 1000 }
        )
    }

    private func runEventRead(_ tracker: AppTracker) async {
        tracker.scheduleEventReadForTesting(pid: pidA, source: .frontmostPoll)
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
    }

    func testQuietSecondEventReadReusesCachedTable() async {
        let counters = CGCallCounters()
        let tracker = makeCountingTracker(probeBox: ProbeBox(value: [cgWindowA]), counters: counters)
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)  // 캐시가 없어 탐색 후 전체 목록을 수집해 캐시 생성.
        XCTAssertNotNil(tracker.cgSnapshotCacheForTesting())
        let capturesAfterFirst = counters.captures

        await runEventRead(tracker)  // 탐색 결과가 같으면 캐시를 재사용해 전체 수집 횟수 유지.
        XCTAssertEqual(counters.captures, capturesAfterFirst)
    }

    func testProbeChangeForcesFreshCapture() async {
        let counters = CGCallCounters()
        let probeBox = ProbeBox(value: [cgWindowA])
        let tracker = makeCountingTracker(probeBox: probeBox, counters: counters)
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)
        let capturesAfterFirst = counters.captures

        probeBox.value = [cgWindowA, cgWindowB]  // 탭 전환 등으로 화면에 보이는 창 집합 변경.
        await runEventRead(tracker)
        XCTAssertEqual(counters.captures, capturesAfterFirst + 1)
    }

    func testUnavailableProbeInvalidatesCachedComparisonUntilAValidPairIsCaptured() async {
        let counters = CGCallCounters()
        let probeBox = ProbeBox(value: [cgWindowA])
        let tracker = makeCountingTracker(probeBox: probeBox, counters: counters)
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        XCTAssertEqual(counters.captures, 1)

        probeBox.value = nil
        await runEventRead(tracker)
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        XCTAssertEqual(counters.captures, 2)

        probeBox.value = [cgWindowA]
        await runEventRead(tracker)
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        XCTAssertEqual(counters.captures, 3)

        await runEventRead(tracker)
        XCTAssertFalse(tracker.hasPendingEventReadForTesting(pid: pidA))
        XCTAssertEqual(counters.captures, 3)
    }

    func testEventGenerationBumpForcesFreshCapture() async {
        let counters = CGCallCounters()
        let tracker = makeCountingTracker(probeBox: ProbeBox(value: [cgWindowA]), counters: counters)
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)
        let capturesAfterFirst = counters.captures

        tracker.bumpCGEventGenerationForTesting()  // 중간에 AX·workspace 이벤트 도착.
        await runEventRead(tracker)
        XCTAssertEqual(counters.captures, capturesAfterFirst + 1)
    }

    func testCacheExpiryForcesFreshCapture() async {
        let counters = CGCallCounters()
        let uptime = UptimeBox(value: 1000)
        let tracker = makeCountingTracker(
            probeBox: ProbeBox(value: [cgWindowA]),
            counters: counters,
            uptime: uptime
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)
        let capturesAfterFirst = counters.captures

        uptime.value = 1000 + CGSnapshotReuseDecision.defaultMaxCacheAge + 0.1
        await runEventRead(tracker)
        XCTAssertEqual(counters.captures, capturesAfterFirst + 1)
    }

    func testKillSwitchCapturesEveryTimeAndNeverProbes() async {
        let counters = CGCallCounters()
        let tracker = makeCountingTracker(
            reuseEnabled: false,
            probeBox: ProbeBox(value: [cgWindowA]),
            counters: counters
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)
        await runEventRead(tracker)
        // 재사용 기능을 끄면 이벤트 조회마다 전체 CG 목록을 새로 읽음.
        // 작업 변화가 없어 스냅샷도 재구성하지 않으므로 화면 내 ID 탐색 횟수는 0.
        XCTAssertEqual(counters.captures, 2)
        XCTAssertEqual(counters.probes, 0)
        XCTAssertNil(tracker.cgSnapshotCacheForTesting())
    }

    /// AX에 나온 창이 캐시에서 하위 레이어로 분류됐으면 새 CG 목록으로 재확인.
    /// 관찰자·시각·이벤트·화면 내 ID를 고정해 이 조건만 추가 조회를 유발하는지 검증.
    func testCachedBelowLayerVetoForcesFreshCaptureAndSeatsRaisedWindow() async {
        let counters = CGCallCounters()
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([
                makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window"),
                makeSnapshot(pid: pidA, cgWindowID: cgWindowB, title: "Raised"),
            ])
        ])
        let table = SnapshotBox(
            value: AppTrackerCGWindowSnapshot(
                allWindowIDs: [cgWindowA],
                onScreenWindowIDs: [cgWindowA],
                windowIDsByPID: [pidA: [cgWindowA]],
                alphaByWindowID: [:],
                belowNormalLayerWindowIDs: [cgWindowB]
            )
        )
        let onScreen: Set<CGWindowID> = [cgWindowA]
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: {
                counters.noteCapture()
                return table.value
            },
            onScreenWindowIDsProvider: {
                counters.noteProbe()
                return onScreen
            },
            eventAXAsyncEnabled: true,
            cgSnapshotReuseEnabled: true,
            uptimeProvider: { 1000 }
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        tracker.setObserverActiveForTesting(pid: pidA, active: true)

        await runEventRead(tracker)  // 캐시를 생성하되 데스크톱 레이어의 B는 작업 항목에서 제외.
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowB])
        let tokenA = tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA]?.token
        let capturesAfterFirst = counters.captures

        // 화면 밖의 B가 layer 0으로 올라와도 화면 내 layer-0 ID 목록은 그대로 유지.
        table.value = AppTrackerCGWindowSnapshot(
            allWindowIDs: [cgWindowA, cgWindowB],
            onScreenWindowIDs: [cgWindowA],
            windowIDsByPID: [pidA: [cgWindowA, cgWindowB]],
            alphaByWindowID: [:]
        )
        await runEventRead(tracker)

        XCTAssertEqual(counters.captures, capturesAfterFirst + 1)
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowB])
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA]?.token, tokenA)
    }

    /// CG 조회 실패 시 하위 레이어 여부를 확정할 수 없어 작업을 일시 등록.
    /// 다음 정상 조회에서 하위 레이어로 확인되면 해당 작업 제거.
    func testFailedCaptureSeatsDesktopLayerWindowUntilNextSuccessfulRound() async {
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([
                makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Window"),
                makeSnapshot(pid: pidA, cgWindowID: cgWindowB, title: ""),
            ])
        ])
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))

        tracker.runPeriodicBatchForTesting(cgSnapshot: .failed)
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowB])

        tracker.runPeriodicBatchForTesting(
            cgSnapshot: AppTrackerCGWindowSnapshot(
                allWindowIDs: [cgWindowA],
                onScreenWindowIDs: [cgWindowA],
                windowIDsByPID: [pidA: [cgWindowA]],
                alphaByWindowID: [:],
                belowNormalLayerWindowIDs: [cgWindowB]
            )
        )
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowB])
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA])
    }

    // MARK: - 창 제거 알림 후 상태 재확인

    /// 창 종료 이벤트는 제한 시간 있는 백그라운드 조회 사용, 메인 액터의 무제한 AX 대기 금지.
    func testWindowDestroyedUsesTimedBackgroundReadNeverUntimedMainActorRead() async {
        let reader = PeriodicBatchReader(resultsByPID: [pidA: .success([])])
        let emptyCG = AppTrackerCGWindowSnapshot(
            allWindowIDs: [],
            onScreenWindowIDs: [],
            windowIDsByPID: [:],
            alphaByWindowID: [:]
        )
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: { emptyCG },
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))

        tracker.destroyForTesting(pid: pidA, cgWindowID: cgWindowA)

        XCTAssertEqual(reader.untimedReadCount, 0, "창 제거 이벤트를 처리할 때 메인 액터에서 시간제한 없이 AX를 조회해서는 안 된다")
        XCTAssertTrue(tracker.hasPendingEventReadForTesting(pid: pidA))
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(reader.readCount, 1)
        XCTAssertEqual(reader.untimedReadCount, 0)
        // AX와 CG 전체 목록 양쪽에서 사라진 창은 작업에서도 제거.
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[cgWindowA])
    }

    /// 창 종료 후속 조회 중 같은 앱의 다른 창을 최소화해도 종료 확인을 다시 예약.
    /// 무효화된 조회를 재시도하지 않으면 3초 tombstone 만료 뒤 숨긴 작업이 계속 남는 회귀 방지.
    func testMinimizeDuringDestroyFollowUpReadStillReconcilesTheDestroy() async {
        let hidden: CGWindowID = 91
        let minimized: CGWindowID = 92
        let reader = PeriodicBatchReader(
            resultsByPID: [pidA: .success([makeSnapshot(pid: pidA, cgWindowID: minimized, title: "Other")])],
            blocksTimedReads: true
        )
        let bothInCG = AppTrackerCGWindowSnapshot(
            allWindowIDs: [hidden, minimized],
            onScreenWindowIDs: [minimized],
            windowIDsByPID: [pidA: [hidden, minimized]],
            alphaByWindowID: [:]
        )
        let tracker = AppTracker(
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            cgSnapshotProvider: { bothInCG },
            eventAXAsyncEnabled: true
        )
        var app = makeApp(pid: pidA, cgWindowID: hidden)
        app.windowsByID[minimized] = WindowEntry(
            cgWindowID: minimized,
            token: "tabgrp-\(pidA)-s2",
            title: "Other",
            bounds: CGRect(x: 10, y: 20, width: 500, height: 400),
            isMinimized: false,
            isFocused: false,
            everSeenVisible: true
        )
        app.windowOrder.append(minimized)
        tracker.installFixtureForTesting(app)

        tracker.destroyForTesting(pid: pidA, cgWindowID: hidden)
        XCTAssertTrue(tracker.hasPendingEventReadForTesting(pid: pidA))
        tracker.minimizeForTesting(pid: pidA, cgWindowID: minimized)

        reader.releaseOne()  // 세대가 바뀌어 소멸 이벤트의 조회 결과 폐기.
        await waitUntil { reader.readCount == 2 }
        reader.releaseOne()  // 후속 조회 완료.
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }

        XCTAssertNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[hidden])
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pidA)?.windowsByID[minimized])
    }

    func testIssueLogCountsOnlyLandedTimedPeriodicUnreadRoundsAndCleansUpPID() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/issue-log-tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = IssueLog(directory: directory, enabled: true, schedulesTimer: false)
        let reader = PeriodicBatchReader(resultsByPID: [pidA: .unread(.cannotComplete)])
        let tracker = AppTracker(
            issueLog: log,
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        for round in 1...6 {
            tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
            await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
            XCTAssertEqual(log.entries().count, round < 3 ? 0 : 1)
        }
        XCTAssertEqual(log.entries().first?.kind, .appUnreadable)
        XCTAssertEqual(log.entries().first?.count, 1)
        XCTAssertEqual(log.entries().first?.bundleID, "com.example.fixture\(pidA)")
        tracker.stop()
        tracker.installFixtureForTesting(makeApp(pid: pidA, cgWindowID: cgWindowA))
        for round in 1...3 {
            tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
            await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
            XCTAssertEqual(log.entries().first?.count, round < 3 ? 1 : 2)
        }
        tracker.stop()
    }

    func testIssueLogFindsNewSeatInAlreadyTrackedProcessWithoutInventoryLog() async throws {
        let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("build/issue-log-tests/\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let log = IssueLog(directory: directory, enabled: true, schedulesTimer: false)
        let inventory = WindowInventoryAnomalyLog(
            configuration: .init(
                enabled: false,
                directoryURL: directory,
                maxFileSize: 1024,
                archiveCount: 1
            )
        )
        let reader = PeriodicBatchReader(resultsByPID: [
            pidA: .success([makeSnapshot(pid: pidA, cgWindowID: cgWindowA, title: "Private new window")])
        ])
        let tracker = AppTracker(
            inventoryLog: inventory,
            issueLog: log,
            reader: reader,
            processProvider: BatchFixedProcessProvider(),
            eventAXAsyncEnabled: true
        )
        var app = makeApp(pid: pidA, cgWindowID: cgWindowA)
        app.windowsByID = [:]
        app.windowOrder = []
        tracker.installFixtureForTesting(app)
        tracker.runPeriodicBatchForTesting(cgSnapshot: cgSnapshot())
        await waitUntil { !tracker.hasPendingEventReadForTesting(pid: self.pidA) }
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pidA)?.windowOrder, [cgWindowA])
        XCTAssertEqual(log.entries().map(\.kind), [.seatCreatedBySweep])
        XCTAssertTrue(IssueList.rows(log.entries()).isEmpty)
        XCTAssertTrue(log.reportLines().first?.hasPrefix("observation ") == true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: inventory.currentFileURL.path))
        tracker.stop()
    }

    private func cgSnapshot() -> AppTrackerCGWindowSnapshot {
        AppTrackerCGWindowSnapshot(
            allWindowIDs: [cgWindowA, cgWindowB],
            onScreenWindowIDs: [cgWindowA, cgWindowB],
            windowIDsByPID: [pidA: [cgWindowA], pidB: [cgWindowB]],
            alphaByWindowID: [:]
        )
    }

    private func makeApp(pid: pid_t, cgWindowID: CGWindowID, bundleID: String? = nil) -> AppEntry {
        let seat = WindowEntry(
            cgWindowID: cgWindowID,
            token: "tabgrp-\(pid)-s1",
            title: "Window",
            bounds: CGRect(x: 10, y: 20, width: 500, height: 400),
            isMinimized: false,
            isFocused: true,
            everSeenVisible: true
        )
        return AppEntry(
            pid: pid,
            bundleIdentifier: bundleID ?? "com.example.fixture\(pid)",
            appName: "Fixture\(pid)",
            activationPolicy: .regular,
            executablePath: "/Applications/Fixture.app",
            windowsByID: [cgWindowID: seat],
            windowOrder: [cgWindowID],
            isHidden: false
        )
    }

    private func makeSnapshot(pid: pid_t, cgWindowID: CGWindowID, title: String) -> AXWindowSnapshot {
        AXWindowSnapshot(
            pid: pid,
            cgWindowID: cgWindowID,
            titleRead: .value(title),
            bounds: CGRect(x: 10, y: 20, width: 500, height: 400),
            role: kAXWindowRole as String,
            subrole: kAXStandardWindowSubrole as String,
            isMinimized: false,
            isFocusedWindow: true,
            element: AXUIElementCreateApplication(pid)
        )
    }

    /// MainActor를 양보하며 완료 대기. 부재 검증에서 명시한 경우 외에는 시간 초과를 실패로 기록.
    private func waitUntil(
        timeoutNanoseconds: UInt64 = 2_000_000_000,
        allowsTimeout: Bool = false,
        file: StaticString = #filePath,
        line: UInt = #line,
        _ condition: @escaping @MainActor () -> Bool
    ) async {
        let start = DispatchTime.now().uptimeNanoseconds
        while !condition(), DispatchTime.now().uptimeNanoseconds - start < timeoutNanoseconds {
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        if !allowsTimeout {
            XCTAssertTrue(condition(), "비동기 조건 대기 시간 초과", file: file, line: line)
        }
    }
}

/// PID별 AX 결과와 완료 시점을 제어하는 조회 대역. 선택적으로 세마포어에서 대기.
private final class PeriodicBatchReader: AppTrackerWindowReading, @unchecked Sendable {
    private let lock = NSLock()
    private let semaphore = DispatchSemaphore(value: 0)
    private var count = 0
    private var untimedCount = 0
    private let resultsByPID: [pid_t: AXWindowReadResult]
    private let blocksTimedReads: Bool

    init(resultsByPID: [pid_t: AXWindowReadResult], blocksTimedReads: Bool = false) {
        self.resultsByPID = resultsByPID
        self.blocksTimedReads = blocksTimedReads
    }

    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }

    func releaseOne() {
        semaphore.signal()
    }

    func windows(forPID pid: pid_t) -> [AXWindowSnapshot] { [] }

    var untimedReadCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return untimedCount
    }

    func windowReadResult(forPID pid: pid_t) -> AXWindowReadResult {
        lock.lock()
        untimedCount += 1
        lock.unlock()
        return resultsByPID[pid] ?? .unread(.cannotComplete)
    }

    func inventoryWindows(forPID pid: pid_t, messagingTimeout: TimeInterval) -> AXWindowReadResult {
        lock.lock()
        count += 1
        lock.unlock()
        if blocksTimedReads { semaphore.wait() }
        return resultsByPID[pid] ?? .unread(.cannotComplete)
    }
}

private final class CGCallCounters: @unchecked Sendable {
    private let lock = NSLock()
    private var captureCount = 0
    private var probeCount = 0

    func noteCapture() {
        lock.lock()
        captureCount += 1
        lock.unlock()
    }
    func noteProbe() {
        lock.lock()
        probeCount += 1
        lock.unlock()
    }

    var captures: Int {
        lock.lock()
        defer { lock.unlock() }
        return captureCount
    }
    var probes: Int {
        lock.lock()
        defer { lock.unlock() }
        return probeCount
    }
}

private final class ProbeBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: Set<CGWindowID>?

    init(value: Set<CGWindowID>?) { self.storage = value }

    var value: Set<CGWindowID>? {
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

private final class SnapshotBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: AppTrackerCGWindowSnapshot

    init(value: AppTrackerCGWindowSnapshot) { self.storage = value }

    var value: AppTrackerCGWindowSnapshot {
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

private final class UptimeBox: @unchecked Sendable {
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

private struct BatchFixedProcessProvider: AppTrackerProcessProviding {
    var deadPIDs: Set<pid_t> = []

    func isAlive(pid: pid_t) -> Bool { !deadPIDs.contains(pid) }

    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity {
        ScanAdmissionDecision.ProcessIdentity(pid: pid, startTimeSec: 1, startTimeUsec: 2, bundleID: bundleID)
    }
}

private final class BatchMutableProcessProvider: AppTrackerProcessProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var generation: Int64 = 1

    func advanceGeneration() {
        lock.lock()
        generation += 1
        lock.unlock()
    }

    func isAlive(pid: pid_t) -> Bool { true }

    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity {
        lock.lock()
        let current = generation
        lock.unlock()
        return ScanAdmissionDecision.ProcessIdentity(
            pid: pid,
            startTimeSec: current,
            startTimeUsec: 0,
            bundleID: bundleID
        )
    }
}
