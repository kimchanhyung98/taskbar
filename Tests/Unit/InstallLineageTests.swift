import XCTest

@testable import Taskbar

final class InstallLineageTests: XCTestCase {
    func testMissingDomainIsPristine() {
        XCTAssertEqual(InstallLineage.classify(persistentDomain: nil), .pristine)
    }

    func testEmptyDomainIsPristine() {
        XCTAssertEqual(InstallLineage.classify(persistentDomain: [:]), .pristine)
    }

    func testAnyExistingKeyIsPriorUse() {
        XCTAssertEqual(InstallLineage.classify(persistentDomain: ["existing": true]), .priorUse)
    }

    func testVersion075DefaultDomainIsPriorUse() {
        let domain: [String: Any] = [
            "io.github.kimchanhyung98.taskbar.dockSize": "medium",
            "io.github.kimchanhyung98.taskbar.hoverStyle": "standard",
            "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.delay": 1.0,
            "io.github.kimchanhyung98.taskbar.autoHide.nativeDock.lastEnabledDelay": 1.0,
            "io.github.kimchanhyung98.taskbar.autoHide.edge.delay": 0.1,
            "io.github.kimchanhyung98.taskbar.autoHide.edge.lastEnabledDelay": 0.1,
            "keptAppBundleIDsV3": [String](),
            "messagingBundleIDsV2": [String](),
            "messagingOptOutBundleIDsV2": [String](),
        ]

        XCTAssertEqual(InstallLineage.classify(persistentDomain: domain), .priorUse)
    }

    func testMissingBundleIdentifierFailsClosed() {
        XCTAssertEqual(InstallLineage.capture(bundleID: nil), .priorUse)
        XCTAssertEqual(InstallLineage.capture(bundleID: ""), .priorUse)
    }
}
