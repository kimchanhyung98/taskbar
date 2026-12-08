import XCTest

final class ScheduledUpdatePresentationTests: XCTestCase {

    func testBetaChannelRequiresExplicitChoiceAndRestoresItAcrossInstances() throws {
        let suite = "UpdateChannelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UpdateChannelPreferences(defaults: defaults)

        XCTAssertFalse(preferences.receivesBetaUpdates)
        XCTAssertTrue(preferences.allowedChannels.isEmpty)
        XCTAssertNil(defaults.persistentDomain(forName: suite))

        preferences.receivesBetaUpdates = true
        let restored = UpdateChannelPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertTrue(restored.receivesBetaUpdates)
        XCTAssertEqual(restored.allowedChannels, ["beta"])

        restored.receivesBetaUpdates = false
        let disabled = UpdateChannelPreferences(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        XCTAssertFalse(disabled.receivesBetaUpdates)
        XCTAssertTrue(disabled.allowedChannels.isEmpty)
    }

    func testInvalidBetaPreferenceDoesNotOptIntoPrereleases() throws {
        let suite = "UpdateChannelTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let preferences = UpdateChannelPreferences(defaults: defaults)
        for value: Any in ["true", 1, [true]] {
            defaults.set(value, forKey: "io.github.kimchanhyung98.taskbar.receivesBetaUpdates")
            XCTAssertFalse(preferences.receivesBetaUpdates)
            XCTAssertTrue(preferences.allowedChannels.isEmpty)
        }
    }

    func testUpdaterRequiresPackagedHTTPSFeedAndEd25519PublicKey() {
        let feed = "https://updates.example.org/appcast.xml"
        let key = Data(repeating: 0x2A, count: 32).base64EncodedString()
        XCTAssertEqual(
            UpdateFeedConfiguration.feedURL(in: ["SUFeedURL": feed, "SUPublicEDKey": key])?.absoluteString,
            feed
        )
        for partial: [String: Any] in [
            [:], ["SUFeedURL": feed], ["SUPublicEDKey": key],
            ["SUFeedURL": "http://updates.example.org/", "SUPublicEDKey": key],
            ["SUFeedURL": "appcast.xml", "SUPublicEDKey": key],
            ["SUFeedURL": "https://", "SUPublicEDKey": key],
            ["SUFeedURL": feed, "SUPublicEDKey": "not base64"],
            ["SUFeedURL": feed, "SUPublicEDKey": Data(repeating: 1, count: 31).base64EncodedString()],
        ] {
            XCTAssertNil(UpdateFeedConfiguration.feedURL(in: partial))
        }
    }

    /// 처음 확인한 버전은 accessory 앱에서도 사용자가 알 수 있도록 전면 안내.
    func testFirstSightingOfAVersionAnnounces() {
        XCTAssertEqual(
            ScheduledUpdatePresentation.decide(version: "0.9.2", userInitiated: false, announcedVersion: nil),
            .announce
        )
    }

    /// 6시간 주기 재검사에서 같은 버전은 상태 막대 표시만 갱신해 반복 전면 안내 방지.
    func testSameVersionRemindsQuietly() {
        XCTAssertEqual(
            ScheduledUpdatePresentation.decide(version: "0.9.2", userInitiated: false, announcedVersion: "0.9.2"),
            .remindQuietly
        )
    }

    /// 새 버전은 다시 전면 안내.
    func testNewerVersionAnnouncesAgain() {
        XCTAssertEqual(
            ScheduledUpdatePresentation.decide(version: "0.9.3", userInitiated: false, announcedVersion: "0.9.2"),
            .announce
        )
    }

    /// 수동 검사는 Sparkle에 맡기고 자동 안내 이력은 유지.
    func testUserInitiatedDefersToSparkle() {
        XCTAssertEqual(
            ScheduledUpdatePresentation.decide(version: "0.9.2", userInitiated: true, announcedVersion: nil),
            .deferToSparkle
        )
        XCTAssertEqual(
            ScheduledUpdatePresentation.decide(version: "0.9.2", userInitiated: true, announcedVersion: "0.9.2"),
            .deferToSparkle
        )
    }

    /// 다운로드 후 이미 안내한 버전은 백그라운드 검사로 같은 창을 다시 열지 않음.
    func testBackgroundCheckRefusedOnceReadyUpdateWasShown() {
        XCTAssertFalse(
            ScheduledUpdatePresentation.allowsCheck(
                userInitiated: false,
                readyVersion: "0.9.2",
                announcedVersion: "0.9.2"
            )
        )
    }

    /// 다운로드 후 아직 안내하지 않은 버전은 최초 안내 허용.
    func testBackgroundCheckAllowedBeforeReadyUpdateIsShown() {
        XCTAssertTrue(
            ScheduledUpdatePresentation.allowsCheck(userInitiated: false, readyVersion: "0.9.2", announcedVersion: nil)
        )
        XCTAssertTrue(
            ScheduledUpdatePresentation.allowsCheck(
                userInitiated: false,
                readyVersion: "0.9.3",
                announcedVersion: "0.9.2"
            )
        )
    }

    /// 대기 중인 업데이트가 없거나 수동 검사이면 검사 허용.
    func testOtherChecksAlwaysAllowed() {
        XCTAssertTrue(
            ScheduledUpdatePresentation.allowsCheck(userInitiated: false, readyVersion: nil, announcedVersion: "0.9.2")
        )
        XCTAssertTrue(
            ScheduledUpdatePresentation.allowsCheck(
                userInitiated: true,
                readyVersion: "0.9.2",
                announcedVersion: "0.9.2"
            )
        )
    }
}
