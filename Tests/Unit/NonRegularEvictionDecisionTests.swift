import ApplicationServices
import CoreGraphics
import XCTest

/// 일반 앱이 보조 앱으로 바뀌고 실제 창이 없어지면 앱 항목까지 제거하는 조건 검증.
@MainActor
final class NonRegularEvictionDecisionTests: XCTestCase {
    private let pid: pid_t = 5151
    private let cgWindowID: CGWindowID = 99

    func testEvictsOnlyWhenTrackedSeatlessSameGenerationAndKnownNonRegular() {
        XCTAssertEqual(verdict(), .evict)
        XCTAssertEqual(verdict(isTracked: false), .keepUntracked)
        XCTAssertEqual(verdict(isFinder: true), .keepFinder)
        XCTAssertEqual(verdict(hasSeats: true), .keepHasSeats)
        XCTAssertEqual(verdict(identityMatches: false), .keepIdentityChanged)
        XCTAssertEqual(verdict(isRegular: nil), .keepPolicyUnknown)
        XCTAssertEqual(verdict(isRegular: true), .keepRegular)
    }

    func testSeatsOutrankPolicyAndFinderOutranksSeats() {
        // regular가 아니어도 실제 창을 소유한 프로세스는 작업 유지.
        XCTAssertEqual(verdict(hasSeats: true, isRegular: false), .keepHasSeats)
        // Finder는 실제 창의 유무와 무관하게 추적 항목 유지.
        XCTAssertEqual(verdict(isFinder: true, hasSeats: true, isRegular: false), .keepFinder)
    }

    func testTrackerDropsZeroSeatEntryWhenProcessLeftRegular() {
        let provider = EvictionProcessProvider(isRegular: false)
        let tracker = AppTracker(
            reader: EvictionNoopReader(),
            processProvider: provider,
            cgSnapshotProvider: {
                .init(allWindowIDs: [], onScreenWindowIDs: [], windowIDsByPID: [:], alphaByWindowID: [:])
            }
        )
        tracker.installFixtureForTesting(makeApp(pid: pid, cgWindowID: cgWindowID))

        // 아직 regular인 프로세스의 항목은 유지.
        provider.isRegular = true
        XCTAssertEqual(tracker.evictIfNonRegularForTesting(pid: pid), .keepHasSeats)

        // AX·CG 양쪽에서 창이 사라지면 창 작업만 제거하고 앱 추적 유지.
        let emptyCG = AppTrackerCGWindowSnapshot(
            allWindowIDs: [],
            onScreenWindowIDs: [],
            windowIDsByPID: [:],
            alphaByWindowID: [:]
        )
        tracker.reconcileFixtureForTesting(
            pid: pid,
            cgSnapshot: emptyCG,
            now: Date(),
            eligible: [],
            readOutcome: .success(count: 0)
        )
        XCTAssertEqual(tracker.fixtureAppForTesting(pid: pid)?.windowOrder, [])
        XCTAssertEqual(tracker.evictIfNonRegularForTesting(pid: pid), .keepRegular)
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pid))

        // 창이 없는 프로세스가 accessory로 전환되면 추적 항목과 app-* 작업 제거.
        provider.isRegular = false
        XCTAssertEqual(tracker.evictIfNonRegularForTesting(pid: pid), .evict)
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pid))
        XCTAssertTrue(tracker.eventReadStatePIDsForTesting.isEmpty)
        XCTAssertFalse(tracker.snapshot.orderedWindowIDs.contains { $0.rawValue.hasPrefix("app-") })
        XCTAssertEqual(tracker.evictIfNonRegularForTesting(pid: pid), .keepUntracked)
    }

    func testSweepSkipsUnknownPolicyAndFinder() {
        let provider = EvictionProcessProvider(isRegular: nil)
        let tracker = AppTracker(
            reader: EvictionNoopReader(),
            processProvider: provider,
            cgSnapshotProvider: {
                .init(allWindowIDs: [], onScreenWindowIDs: [], windowIDsByPID: [:], alphaByWindowID: [:])
            }
        )
        var seatless = makeApp(pid: pid, cgWindowID: cgWindowID)
        seatless.windowsByID = [:]
        seatless.windowOrder = []
        tracker.installFixtureForTesting(seatless)
        var finder = makeApp(pid: 6161, cgWindowID: 100, bundleID: "com.apple.finder")
        finder.windowsByID = [:]
        finder.windowOrder = []
        tracker.installFixtureForTesting(finder)

        tracker.sweepNonRegularZeroSeatEntriesForTesting()
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: pid), "unknown policy is not evidence")
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: 6161))

        provider.isRegular = false
        tracker.sweepNonRegularZeroSeatEntriesForTesting()
        XCTAssertNil(tracker.fixtureAppForTesting(pid: pid))
        XCTAssertNotNil(tracker.fixtureAppForTesting(pid: 6161), "Finder's persistent entry survives the sweep")
    }

    private func verdict(
        isTracked: Bool = true,
        isFinder: Bool = false,
        hasSeats: Bool = false,
        identityMatches: Bool = true,
        isRegular: Bool? = false
    ) -> NonRegularEvictionDecision.Verdict {
        NonRegularEvictionDecision.verdict(
            isTracked: isTracked,
            isFinder: isFinder,
            hasSeats: hasSeats,
            identityMatches: identityMatches,
            isRegular: isRegular
        )
    }

    private func makeApp(pid: pid_t, cgWindowID: CGWindowID, bundleID: String? = nil) -> AppEntry {
        let seat = WindowEntry(
            cgWindowID: cgWindowID,
            token: "tabgrp-\(pid)-s1",
            title: "Settings",
            bounds: CGRect(x: 10, y: 20, width: 500, height: 400),
            isMinimized: false,
            isFocused: true,
            everSeenVisible: true
        )
        return AppEntry(
            pid: pid,
            bundleIdentifier: bundleID ?? "com.example.menubar\(pid)",
            appName: "MenuBar\(pid)",
            activationPolicy: .regular,
            executablePath: "/Applications/MenuBar.app",
            windowsByID: [cgWindowID: seat],
            windowOrder: [cgWindowID],
            isHidden: false
        )
    }
}

private final class EvictionProcessProvider: AppTrackerProcessProviding, @unchecked Sendable {
    var isRegular: Bool?

    init(isRegular: Bool?) {
        self.isRegular = isRegular
    }

    func isAlive(pid: pid_t) -> Bool { true }

    func identity(pid: pid_t, bundleID: String?) -> ScanAdmissionDecision.ProcessIdentity {
        ScanAdmissionDecision.ProcessIdentity(pid: pid, startTimeSec: 1, startTimeUsec: 2, bundleID: bundleID)
    }

    func isRegularApplication(pid: pid_t) -> Bool? { isRegular }
}

private struct EvictionNoopReader: AppTrackerWindowReading {
    func windows(forPID pid: pid_t) -> [AXWindowSnapshot] { [] }
    func windowReadResult(forPID pid: pid_t) -> AXWindowReadResult { .success([]) }
    func inventoryWindows(forPID pid: pid_t, messagingTimeout: TimeInterval) -> AXWindowReadResult { .success([]) }
}
