import XCTest

@testable import Taskbar

final class BuildProvenanceTests: XCTestCase {
    func testInstalledReleaseBuildGetsNoSuffix() {
        XCTAssertNil(
            BuildProvenance.suffix(
                isDebugBuild: false,
                bundlePath: "/Applications/Taskbar.app"
            )
        )
        XCTAssertNil(
            BuildProvenance.suffix(isDebugBuild: false, bundlePath: NSHomeDirectory() + "/Applications/Taskbar.app")
        )
    }

    func testDebugBuildIsMarkedRegardlessOfLocation() {
        // 로그인 항목이 DerivedData의 개발 번들을 가리키는 경우도 개발 빌드로 판정.
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: true,
                bundlePath:
                    "/Users/someone/Projects/Taskbar/build/DerivedData/Build/Products/Debug/Taskbar.app"
            ),
            String(localized: "Debug Build")
        )
        // Debug 빌드는 Applications로 복사해도 개발 빌드 유지, 경로보다 빌드 종류 우선.
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: true,
                bundlePath: "/Applications/Taskbar.app"
            ),
            String(localized: "Debug Build")
        )
    }

    func testReleaseBuildOutsideApplicationsIsMarked() {
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: false,
                bundlePath:
                    "/Users/someone/Projects/Taskbar/build/ReleaseDD/Build/Products/Release/Taskbar.app"
            ),
            String(localized: "Not Installed")
        )
        // Applications 밖의 복구용 사본도 별도 위치로 식별.
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: false,
                bundlePath:
                    "/Users/someone/Projects/tungsten-edge-rebuild-artifacts/2026-07-25-stage4/rollback/Taskbar.app"
            ),
            String(localized: "Not Installed")
        )
    }

    func testInstalledPrefixRequiresTrailingSlashSoLookalikePathsAreNotInstalled() {
        // Applications 접두사만 같은 다른 디렉터리를 설치 위치로 오인하지 않도록 경계 확인.
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: false,
                bundlePath: "/ApplicationsOld/Taskbar.app"
            ),
            String(localized: "Not Installed")
        )
        XCTAssertEqual(
            BuildProvenance.suffix(isDebugBuild: false, bundlePath: NSHomeDirectory() + "/ApplicationsOld/Taskbar.app"),
            String(localized: "Not Installed")
        )
        XCTAssertEqual(
            BuildProvenance.suffix(isDebugBuild: false, bundlePath: "/Applications/../Downloads/Taskbar.app"),
            String(localized: "Not Installed")
        )
    }

    func testVersionTitleAppendsSuffixWithSeparator() {
        XCTAssertEqual(
            BuildProvenance.versionTitle(
                version: "0.7.0",
                build: "8",
                isDebugBuild: true,
                bundlePath: "/anywhere/Taskbar.app"
            ),
            String(format: String(localized: "Version %@ (%@)"), "0.7.0", "8") + " · "
                + String(localized: "Debug Build")
        )

        XCTAssertEqual(
            BuildProvenance.versionTitle(
                version: "0.7.0",
                build: "8",
                isDebugBuild: false,
                bundlePath: "/Applications/Taskbar.app"
            ),
            String(format: String(localized: "Version %@ (%@)"), "0.7.0", "8")
        )
    }

    func testVersionTitleDegradesExactlyLikeTheOldImplementation() {
        let installed = "/Applications/Taskbar.app"
        XCTAssertEqual(
            BuildProvenance.versionTitle(
                version: "0.7.0",
                build: nil,
                isDebugBuild: false,
                bundlePath: installed
            ),
            String(format: String(localized: "Version %@"), "0.7.0")
        )
        XCTAssertEqual(
            BuildProvenance.versionTitle(
                version: nil,
                build: "8",
                isDebugBuild: false,
                bundlePath: installed
            ),
            String(format: String(localized: "Version (%@)"), "8")
        )
        XCTAssertNil(
            BuildProvenance.versionTitle(
                version: nil,
                build: nil,
                isDebugBuild: false,
                bundlePath: installed
            )
        )
    }

    func testSuffixStillAppendsWhenOnlyOneOfVersionOrBuildIsPresent() {
        XCTAssertEqual(
            BuildProvenance.versionTitle(
                version: "0.7.0",
                build: nil,
                isDebugBuild: true,
                bundlePath: "/tmp/x.app"
            ),
            String(format: String(localized: "Version %@"), "0.7.0") + " · " + String(localized: "Debug Build")
        )
        // 기본 정보가 둘 다 없으면 접미사만으로 빈 행을 만들지 않음.
        XCTAssertNil(
            BuildProvenance.versionTitle(
                version: nil,
                build: nil,
                isDebugBuild: true,
                bundlePath: "/tmp/x.app"
            )
        )
    }
}
