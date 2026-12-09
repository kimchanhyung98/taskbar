import XCTest

final class WindowDisplayTitleTests: XCTestCase {
    func testNonemptyTitleIsReturnedUnchanged() {
        XCTAssertEqual(
            WindowDisplayTitle.resolve(rawTitle: "  System Settings  ", fallbackName: "Fallback"),
            "  System Settings  "
        )
    }

    func testMissingOrBlankTitleUsesFallbackName() {
        for title in [nil, "", " \n\t"] as [String?] {
            XCTAssertEqual(
                WindowDisplayTitle.resolve(rawTitle: title, fallbackName: "System Settings"),
                "System Settings"
            )
        }
    }

    func testMissingBundleIdentifierCanUseAppIDAsFallbackName() {
        let appID = "pid-456"

        XCTAssertEqual(
            WindowDisplayTitle.resolve(rawTitle: nil, fallbackName: appID),
            appID
        )
    }

    func testTaskbarKeepsItsProductSpelling() {
        XCTAssertEqual(
            WindowDisplayTitle.resolve(rawTitle: "Taskbar", fallbackName: "Fallback"),
            "Taskbar"
        )
        XCTAssertEqual(
            WindowDisplayTitle.resolve(rawTitle: nil, fallbackName: "Taskbar"),
            "Taskbar"
        )
    }

    // MARK: - 창 제목의 앱 이름 접미사 제거 (원본 이슈 #41)

    func testTrailingAppNameSuffixIsRemoved() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix("local-dc02 - Google Chrome", appName: "Google Chrome"),
            "local-dc02"
        )
    }

    func testDashVariantsAreRecognized() {
        for separator in [" - ", " — ", " – ", " | ", " · ", "-"] {
            XCTAssertEqual(
                WindowDisplayTitle.trimmingAppNameSuffix("Cursor\(separator)Google Chrome", appName: "Google Chrome"),
                "Cursor",
                "구분자 ‘\(separator)’를 인식해야 합니다."
            )
        }
    }

    func testOnlyTheLastSeparatorIsConsumed() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix(
                "README - macos-dock - Visual Studio Code",
                appName: "Visual Studio Code"
            ),
            "README - macos-dock"
        )
    }

    func testTitleWithoutTheAppNameIsUnchanged() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix("local-dc02", appName: "Google Chrome"),
            "local-dc02"
        )
    }

    func testTitleEqualToTheAppNameIsKept() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix("Google Chrome", appName: "Google Chrome"),
            "Google Chrome"
        )
    }

    /// 앱 이름 제거 후 구분자·공백만 남으면 빈 작업 제목을 막기 위해 원문 유지.
    func testTitleThatWouldBecomeEmptyIsKept() {
        for title in ["- Google Chrome", " - Google Chrome", "— Google Chrome"] {
            XCTAssertEqual(
                WindowDisplayTitle.trimmingAppNameSuffix(title, appName: "Google Chrome"),
                title
            )
        }
    }

    func testAppNameInTheMiddleIsNotTouched() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix("Google Chrome 업데이트 안내", appName: "Google Chrome"),
            "Google Chrome 업데이트 안내"
        )
    }

    /// 앱 이름이 접미사로 반복되는 경우만 제거. 접두사 형태는 원문 유지.
    func testLeadingAppNameIsOutOfScopeForNow() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix("Safari — 시작 페이지", appName: "Safari"),
            "Safari — 시작 페이지"
        )
    }

    func testBlankAppNameIsIgnored() {
        XCTAssertEqual(
            WindowDisplayTitle.trimmingAppNameSuffix("local-dc02 - Google Chrome", appName: "   "),
            "local-dc02 - Google Chrome"
        )
    }
}
