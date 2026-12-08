import XCTest

final class DiagnosticReportTests: XCTestCase {
    private func report() -> DiagnosticReport {
        DiagnosticReport(
            appVersion: "0.13.3 (140)",
            systemVersion: "Version 27.0 (Build 26A428)",
            hardwareModel: "Mac17,9",
            language: "zh-Hans",
            appearance: "dark (follows system)",
            reduceTransparency: false,
            increaseContrast: true,
            displays: ["1512x982@2x", "2560x1440@1x"]
        )
    }

    func testTextListsEveryFieldOnItsOwnLine() {
        XCTAssertEqual(
            report().text,
            """
            Taskbar diagnostics
            app: 0.13.3 (140)
            macOS: Version 27.0 (Build 26A428) · Mac17,9
            language: zh-Hans
            appearance: dark (follows system)
            accessibility: reduceTransparency=0 increaseContrast=1
            displays: 1512x982@2x, 2560x1440@1x
            """
        )
    }

    func testMissingValuesAreSpelledOut() {
        var empty = report()
        empty.appVersion = nil
        empty.hardwareModel = nil
        empty.displays = []
        let lines = empty.text.components(separatedBy: "\n")
        XCTAssertTrue(lines.contains("app: unknown"))
        XCTAssertTrue(lines.contains("macOS: Version 27.0 (Build 26A428)"))
        XCTAssertTrue(lines.contains("displays: none"))
    }
}
