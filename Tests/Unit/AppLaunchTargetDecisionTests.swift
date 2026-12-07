import AppKit
import Foundation
import XCTest

final class AppLaunchTargetDecisionTests: XCTestCase {
    private func candidate(_ path: String, declaresNoWindow: Bool = false) -> AppLaunchTargetDecision.Candidate {
        AppLaunchTargetDecision.Candidate(
            url: URL(fileURLWithPath: path),
            declaresNoWindow: declaresNoWindow
        )
    }

    func testSelectsOuterMainApplicationFromVideoFusionCandidateShape() {
        let outer = candidate("/Applications/VideoFusion-macOS.app")
        let nestedMain = candidate(
            "/Applications/VideoFusion-macOS.app/Contents/Frameworks/VideoFusion-macOS.app",
            declaresNoWindow: true
        )
        let trayHelper = candidate(
            "/Applications/VideoFusion-macOS.app/Contents/Frameworks/VideoFusion-macOSTrayHelper.app",
            declaresNoWindow: true
        )

        XCTAssertEqual(
            AppLaunchTargetDecision.select(
                launchServicesCandidates: [outer, nestedMain, trayHelper],
                preferred: outer
            ),
            outer
        )
    }

    func testNestedPreferredStillSelectsOuterMainApplication() {
        let outer = candidate("/Applications/Example.app")
        let nested = candidate("/Applications/Example.app/Contents/Frameworks/Example.app")

        XCTAssertEqual(
            AppLaunchTargetDecision.select(
                launchServicesCandidates: [nested, outer],
                preferred: nested
            ),
            outer
        )
    }

    func testEligiblePreferredWinsAmongMultipleTopLevelApplications() {
        let first = candidate("/Applications/Example.app")
        let preferred = candidate("/Applications/Example Beta.app")

        XCTAssertEqual(
            AppLaunchTargetDecision.select(
                launchServicesCandidates: [first, preferred],
                preferred: preferred
            ),
            preferred
        )
    }

    func testOnlyHelpersFallBackToPreferredThenFirstCandidate() {
        let first = candidate("/Applications/First Helper.app", declaresNoWindow: true)
        let preferred = candidate("/Applications/Preferred Helper.app", declaresNoWindow: true)

        XCTAssertEqual(
            AppLaunchTargetDecision.select(
                launchServicesCandidates: [first, preferred],
                preferred: preferred
            ),
            preferred
        )
        XCTAssertEqual(
            AppLaunchTargetDecision.select(
                launchServicesCandidates: [first],
                preferred: nil
            ),
            first
        )
        XCTAssertNil(
            AppLaunchTargetDecision.select(
                launchServicesCandidates: [],
                preferred: nil
            )
        )
    }

    func testCanonicalSymlinkPathsAreDeduplicated() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let application = root.appendingPathComponent("Example.app", isDirectory: true)
        let alias = root.appendingPathComponent("Example Alias.app")
        try FileManager.default.createDirectory(at: application, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: alias.path,
            withDestinationPath: application.path
        )
        defer { try? FileManager.default.removeItem(at: root) }

        let candidates = AppLaunchTargetDecision.orderedUniqueCandidates(
            launchServicesCandidates: [
                AppLaunchTargetDecision.Candidate(url: alias, declaresNoWindow: false),
                AppLaunchTargetDecision.Candidate(url: application, declaresNoWindow: false),
            ],
            preferred: nil
        )

        XCTAssertEqual(candidates.count, 1)
        XCTAssertEqual(
            AppLaunchTargetDecision.canonicalPath(alias),
            AppLaunchTargetDecision.canonicalPath(application)
        )
    }

    func testOpenConfigurationDisablesNewInstanceAndRunningSubstitution() {
        let configuration = AppLaunchOpenConfiguration.make()

        XCTAssertFalse(configuration.createsNewApplicationInstance)
        XCTAssertFalse(configuration.allowsRunningApplicationSubstitution)
    }

    @MainActor
    func testExplicitInstalledPathKeepsMatchingApplication() throws {
        try withApplication { url in
            try writeInfo(at: url, bundleID: "test.launch.target")

            let target = AppLaunchController.resolveLaunchTarget(
                bundleID: "test.launch.target",
                preferredURL: url
            )

            XCTAssertEqual(target?.url, url)
            XCTAssertEqual(target?.declaresNoWindow, false)
        }
    }

    @MainActor
    func testExplicitInstalledPathRejectsMissingOrDifferentBundleID() throws {
        try withApplication { url in
            XCTAssertNil(
                AppLaunchController.resolveLaunchTarget(bundleID: "test.launch.target", preferredURL: url)
            )
            try writeInfo(at: url, bundleID: "test.launch.other")
            XCTAssertNil(
                AppLaunchController.resolveLaunchTarget(bundleID: "test.launch.target", preferredURL: url)
            )
        }
    }

    @MainActor
    func testWindowlessFlagsAcceptBooleanNumberAndStringValues() throws {
        try withApplication { url in
            for key in ["LSUIElement", "LSBackgroundOnly"] {
                for value: Any in [true, NSNumber(value: 1), "YeS", "TRUE", "1"] {
                    try writeInfo(at: url, bundleID: "test.launch.target", flags: [key: value])
                    XCTAssertEqual(
                        AppLaunchController.resolveLaunchTarget(
                            bundleID: "test.launch.target",
                            preferredURL: url
                        )?.declaresNoWindow,
                        true,
                        "\(key)=\(value)"
                    )
                }
                for value: Any in [false, NSNumber(value: 0), "false", "0"] {
                    try writeInfo(at: url, bundleID: "test.launch.target", flags: [key: value])
                    XCTAssertEqual(
                        AppLaunchController.resolveLaunchTarget(
                            bundleID: "test.launch.target",
                            preferredURL: url
                        )?.declaresNoWindow,
                        false,
                        "\(key)=\(value)"
                    )
                }
            }
        }
    }

    @MainActor
    func testExplicitInstalledPathReadsReplacedMetadataInsteadOfBundleCache() throws {
        try withApplication { url in
            try writeInfo(at: url, bundleID: "test.launch.target")
            let cachedBundle = try XCTUnwrap(Bundle(url: url))
            XCTAssertEqual(cachedBundle.bundleIdentifier, "test.launch.target")
            XCTAssertEqual(
                AppLaunchController.resolveLaunchTarget(
                    bundleID: "test.launch.target",
                    preferredURL: url
                )?.declaresNoWindow,
                false
            )

            try writeInfo(at: url, bundleID: "test.launch.target", flags: ["LSUIElement": true])
            XCTAssertEqual(
                AppLaunchController.resolveLaunchTarget(
                    bundleID: "test.launch.target",
                    preferredURL: url
                )?.declaresNoWindow,
                true
            )

            try writeInfo(at: url, bundleID: "test.launch.replacement")
            XCTAssertNil(
                AppLaunchController.resolveLaunchTarget(bundleID: "test.launch.target", preferredURL: url)
            )
            XCTAssertEqual(
                AppLaunchController.resolveLaunchTarget(
                    bundleID: "test.launch.replacement",
                    preferredURL: url
                )?.declaresNoWindow,
                false
            )
        }
    }

    private func withApplication(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let url = root.appendingPathComponent("Selected.app", isDirectory: true)
        try FileManager.default.createDirectory(
            at: url.appendingPathComponent("Contents", isDirectory: true),
            withIntermediateDirectories: true
        )
        defer { try? FileManager.default.removeItem(at: root) }
        try body(url)
    }

    private func writeInfo(at url: URL, bundleID: String, flags: [String: Any] = [:]) throws {
        var info: [String: Any] = ["CFBundleIdentifier": bundleID, "CFBundlePackageType": "APPL"]
        info.merge(flags) { _, new in new }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try data.write(to: url.appendingPathComponent("Contents/Info.plist"), options: .atomic)
    }
}
