import AppKit
import XCTest

final class FinderP0Tests: XCTestCase {
    func testFinderTrackableWindowFiltering() {
        let bounds = CGRect(x: 10, y: 10, width: 400, height: 300)

        XCTAssertTrue(
            FinderWindowRules.isTrackable(
                title: "codex-finder-test-alpha-20260505",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                bounds: bounds,
                isMinimized: false
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "访达",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                bounds: bounds,
                isMinimized: false
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "Preview",
                role: "AXWindow",
                subrole: "AXDialog",
                bounds: bounds,
                isMinimized: false
            )
        )
        XCTAssertTrue(
            FinderWindowRules.isTrackable(
                title: "Documents",
                role: "AXWindow",
                subrole: nil,
                bounds: bounds,
                isMinimized: false
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "Downloads",
                role: "AXWindow",
                subrole: "AXStandardWindow",
                bounds: nil,
                isMinimized: false
            )
        )
    }

    // Finder의 최소화 창은 AXDialog로 보고됨. 최소화 상태와 함께 확인하고 프레임·일반 제목 필터도 적용.
    func testFinderTrackableAdmitsMinimizedDialogSubroleOnly() {
        let bounds = CGRect(x: 297, y: 611, width: 1227, height: 504)

        XCTAssertTrue(
            FinderWindowRules.isTrackable(
                title: "Backup",
                role: "AXWindow",
                subrole: "AXDialog",
                bounds: bounds,
                isMinimized: true
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "Backup",
                role: "AXWindow",
                subrole: "AXDialog",
                bounds: bounds,
                isMinimized: false
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "Backup",
                role: "AXSheet",
                subrole: "AXDialog",
                bounds: bounds,
                isMinimized: true
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "访达",
                role: "AXWindow",
                subrole: "AXDialog",
                bounds: bounds,
                isMinimized: true
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "Backup",
                role: "AXWindow",
                subrole: "AXDialog",
                bounds: CGRect(x: 0, y: 0, width: 30, height: 30),
                isMinimized: true
            )
        )
        XCTAssertFalse(
            FinderWindowRules.isTrackable(
                title: "Backup",
                role: "AXWindow",
                subrole: "AXFloatingWindow",
                bounds: bounds,
                isMinimized: true
            )
        )
    }

    func testAppTrackerEligibilityAdmitsMinimizedFinderDialogButNotOtherApps() {
        let eligibility = AppTrackerWindowEligibility()
        let bounds = CGRect(x: 297, y: 611, width: 1227, height: 504)
        let finder = AppTrackerWindowEligibility.Application(
            bundleIdentifier: FinderWindowRules.bundleIdentifier,
            appName: "Finder",
            activationPolicy: .regular,
            executablePath: "/System/Library/CoreServices/Finder.app/Contents/MacOS/Finder"
        )
        let other = AppTrackerWindowEligibility.Application(
            bundleIdentifier: "com.apple.TextEdit",
            appName: "TextEdit",
            activationPolicy: .regular,
            executablePath: "/System/Applications/TextEdit.app/Contents/MacOS/TextEdit"
        )

        XCTAssertTrue(
            eligibility.isEligible(
                title: "Backup",
                role: kAXWindowRole as String,
                subrole: kAXDialogSubrole as String,
                bounds: bounds,
                alpha: 1,
                isMinimized: true,
                isBelowNormalLayer: false,
                application: finder
            )
        )
        XCTAssertFalse(
            eligibility.isEligible(
                title: "Backup",
                role: kAXWindowRole as String,
                subrole: kAXDialogSubrole as String,
                bounds: bounds,
                alpha: 1,
                isMinimized: false,
                isBelowNormalLayer: false,
                application: finder
            )
        )
        XCTAssertFalse(
            eligibility.isEligible(
                title: "Untitled",
                role: kAXWindowRole as String,
                subrole: kAXDialogSubrole as String,
                bounds: bounds,
                alpha: 1,
                isMinimized: true,
                isBelowNormalLayer: false,
                application: other
            )
        )
    }
}
