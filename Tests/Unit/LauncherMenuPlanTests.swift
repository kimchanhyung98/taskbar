import AppKit
import XCTest

@testable import Taskbar

final class LauncherMenuPlanTests: XCTestCase {

    @MainActor
    func testFinderLauncherKeepsFolderCommandsWithoutQuitItems() {
        for isRunning in [false, true] {
            let launcher = LauncherChip(
                bundleID: FinderTaskbarPolicy.bundleID,
                isRunning: isRunning,
                isHidden: false,
                isLaunching: false,
                scale: 1,
                windowEntriesProvider: { [] },
                onActivateWindow: { _ in },
                membershipItems: [],
                onOpen: { _ in }
            )

            let titles = launcher.buildLauncherMenu().items.map(\.title)
            XCTAssertEqual(titles.contains(String(localized: "Go to Folder…")), isRunning)
            XCTAssertEqual(titles.contains(String(localized: "Connect to Server…")), isRunning)
            XCTAssertEqual(titles.contains(String(localized: "Open")), !isRunning)
            XCTAssertFalse(titles.contains(String(localized: "Quit App")))
            XCTAssertFalse(titles.contains(String(localized: "Force Quit")))
        }
    }

    @MainActor
    func testFinderHasNoQuitOrForceQuitMenuItems() {
        for pid: pid_t? in [nil, 123] {
            let menu = NSMenu()
            AppMenuBuilder.appendQuitItems(
                to: menu,
                bundleID: FinderTaskbarPolicy.bundleID,
                pid: pid,
                onForceQuit: {},
                onQuit: {}
            )
            XCTAssertTrue(menu.items.isEmpty)
        }
    }

    @MainActor
    func testForceQuitRequiresTheSelectedProcessToMatchTheApp() {
        let menu = NSMenu()
        AppMenuBuilder.appendQuitItems(
            to: menu,
            bundleID: "invalid.taskbar.test.app",
            pid: ProcessInfo.processInfo.processIdentifier
        ) {}
        XCTAssertEqual(menu.numberOfItems, 1)
        XCTAssertFalse(menu.items.contains(where: \.isAlternate))
    }

    @MainActor
    func testMatchingSelectedProcessReceivesForceQuitRequest() throws {
        let selected = ForceQuitApplication()
        let other = ForceQuitApplication()
        var lookedUpPIDs: [pid_t] = []
        var startTimePIDs: [pid_t] = []
        let menu = NSMenu()
        AppMenuBuilder.appendQuitItems(
            to: menu,
            bundleID: selected.bundleIdentifier,
            pid: 202,
            runningApplication: {
                lookedUpPIDs.append($0)
                return $0 == 202 ? selected : other
            },
            processStartTime: {
                startTimePIDs.append($0)
                return timeval(tv_sec: 20, tv_usec: 3)
            },
            onQuit: {}
        )

        try performForceQuit(in: menu)

        XCTAssertEqual(lookedUpPIDs, [202])
        XCTAssertEqual(startTimePIDs, [202, 202])
        XCTAssertEqual(selected.forceQuitRequests, 1)
        XCTAssertEqual(other.forceQuitRequests, 0)
    }

    @MainActor
    func testForceQuitRejectsAnExitedProcessAtSelection() throws {
        let application = ForceQuitApplication()
        let menu = NSMenu()
        AppMenuBuilder.appendQuitItems(
            to: menu,
            bundleID: application.bundleIdentifier,
            pid: 202,
            runningApplication: { _ in application },
            processStartTime: { _ in timeval(tv_sec: 20, tv_usec: 3) },
            onQuit: {}
        )
        application.reportsTerminated = true

        try performForceQuit(in: menu)

        XCTAssertEqual(application.forceQuitRequests, 0)
    }

    @MainActor
    func testForceQuitRejectsChangedOrUnavailableStartTimeAtSelection() throws {
        for changedStart: timeval? in [timeval(tv_sec: 21, tv_usec: 3), timeval(tv_sec: 20, tv_usec: 4), nil] {
            let application = ForceQuitApplication()
            var start: timeval? = timeval(tv_sec: 20, tv_usec: 3)
            let menu = NSMenu()
            AppMenuBuilder.appendQuitItems(
                to: menu,
                bundleID: application.bundleIdentifier,
                pid: 202,
                runningApplication: { _ in application },
                processStartTime: { _ in start },
                onQuit: {}
            )
            start = changedStart

            try performForceQuit(in: menu)

            XCTAssertEqual(application.forceQuitRequests, 0)
        }
    }

    @MainActor
    private func performForceQuit(in menu: NSMenu) throws {
        XCTAssertEqual(menu.numberOfItems, 2)
        let item = try XCTUnwrap(menu.items.last)
        XCTAssertTrue(item.isAlternate)
        let target = try XCTUnwrap(item.target as? NSObject)
        let action = try XCTUnwrap(item.action)
        _ = target.perform(action)
    }

    @MainActor
    func testPinnedForceQuitCallbackKeepsItsOptionAlternate() {
        let menu = NSMenu()
        AppMenuBuilder.appendQuitItems(to: menu, bundleID: "invalid.taskbar.test.app", onForceQuit: {}, onQuit: {})
        XCTAssertEqual(menu.numberOfItems, 2)
        XCTAssertEqual(menu.items.last?.isAlternate, true)
        XCTAssertEqual(menu.items.last?.keyEquivalentModifierMask, [.option])
    }

    @MainActor
    func testBrowserCommandsAppearOnSupportedPinsAndCards() {
        for pid: pid_t? in [nil, 123] {
            for browser in SupportedBrowser.allCases {
                let menu = NSMenu()
                AppMenuBuilder.appendBrowserItems(to: menu, bundleID: browser.rawValue, pid: pid)
                XCTAssertEqual(
                    menu.items.map(\.title),
                    [String(localized: "New Tab"), String(localized: "New Private Window")]
                )
            }
            let other = NSMenu()
            AppMenuBuilder.appendBrowserItems(to: other, bundleID: "com.apple.finder", pid: pid)
            XCTAssertEqual(other.numberOfItems, 0)
        }
    }

    func testRunningNotHiddenShowsHideAndQuit() {
        let kinds = LauncherMenuPlan.itemKinds(
            isRunning: true,
            isHidden: false,
            hasWindows: false,
            hasMembership: false
        )
        XCTAssertEqual(kinds, [.hide, .quit])
    }

    func testRunningHiddenShowsShowAndQuit() {
        let kinds = LauncherMenuPlan.itemKinds(isRunning: true, isHidden: true, hasWindows: false, hasMembership: false)
        XCTAssertEqual(kinds, [.show, .quit])
    }

    func testNotRunningNoMembershipShowsOpenOnly() {
        let kinds = LauncherMenuPlan.itemKinds(
            isRunning: false,
            isHidden: false,
            hasWindows: false,
            hasMembership: false
        )
        XCTAssertEqual(kinds, [.open])
    }

    func testNotRunningWithMembershipShowsOpenAndMembership() {
        let kinds = LauncherMenuPlan.itemKinds(
            isRunning: false,
            isHidden: false,
            hasWindows: false,
            hasMembership: true
        )
        XCTAssertEqual(kinds, [.open, .membership])
    }

    func testRunningWithMembershipShowsAll() {
        let kinds = LauncherMenuPlan.itemKinds(isRunning: true, isHidden: false, hasWindows: false, hasMembership: true)
        XCTAssertEqual(kinds, [.hide, .membership, .quit])
    }

    func testRunningWithWindowsStartsWithWindowList() {
        let kinds = LauncherMenuPlan.itemKinds(isRunning: true, isHidden: false, hasWindows: true, hasMembership: true)
        XCTAssertEqual(kinds, [.windowList, .hide, .membership, .quit])

        let notRunning = LauncherMenuPlan.itemKinds(
            isRunning: false,
            isHidden: false,
            hasWindows: true,
            hasMembership: false
        )
        XCTAssertFalse(notRunning.contains(.windowList), "실행 중이 아닌 앱의 메뉴에는 창 목록이 없어야 한다")
    }

    func testQuitIsAlwaysLastWhenPresent() {
        for isRunning in [true, false] {
            for isHidden in [true, false] {
                for hasWindows in [true, false] {
                    for hasMembership in [true, false] {
                        let kinds = LauncherMenuPlan.itemKinds(
                            isRunning: isRunning,
                            isHidden: isHidden,
                            hasWindows: hasWindows,
                            hasMembership: hasMembership
                        )
                        guard kinds.contains(.quit) else { continue }
                        XCTAssertEqual(
                            kinds.last,
                            .quit,
                            "running=\(isRunning) hidden=\(isHidden) windows=\(hasWindows) membership=\(hasMembership) → \(kinds)"
                        )
                    }
                }
            }
        }
    }

}

private final class ForceQuitApplication: NSRunningApplication, @unchecked Sendable {
    var reportsTerminated = false
    var forceQuitRequests = 0

    override var bundleIdentifier: String? { "test.taskbar.force-quit" }
    override var isTerminated: Bool { reportsTerminated }

    override func forceTerminate() -> Bool {
        forceQuitRequests += 1
        return true
    }
}
