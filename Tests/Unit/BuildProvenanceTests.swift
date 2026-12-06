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
    }

    func testDebugBuildIsMarkedRegardlessOfLocation() {
        // 事故现场：登录项钉在 DerivedData 上，开机起来的是这个包。
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: true,
                bundlePath:
                    "/Users/someone/Projects/Taskbar/build/DerivedData/Build/Products/Debug/Taskbar.app"
            ),
            String(localized: "Debug Build")
        )
        // 开发构建即使被拷进 /Applications 也仍然是开发构建：Debug 判断优先于位置判断。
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
        // 回滚备份包也在 /Applications 之外，同样要能认出来。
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
        // 少了结尾斜杠就会把这个路径误判成已安装位置。
        XCTAssertEqual(
            BuildProvenance.suffix(
                isDebugBuild: false,
                bundlePath: "/ApplicationsOld/Taskbar.app"
            ),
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
        // 两者都缺时整行不显示，后缀也不该凭空造出一行。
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
