import XCTest

@MainActor
final class MessagingAppStoreTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suite = "test-messaging-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        super.tearDown()
    }

    func testBuiltinBadgeClassificationNeedsNoStoredMembership() {
        let store = MessagingAppStore(defaults: defaults)
        XCTAssertTrue(store.isMessagingApp("com.apple.MobileSMS"))
        XCTAssertFalse(store.isMessagingApp("com.example.nothing"))
        XCTAssertFalse(store.isMessagingApp(""))
        XCTAssertTrue(defaults.persistentDomain(forName: suite)?.isEmpty ?? true)
    }

    func testLegacyManualBadgeClassificationIsReadWithoutMigrationWrites() {
        defaults.set(["custom.chat"], forKey: "messagingBundleIDs")
        let before = defaults.persistentDomain(forName: suite)! as NSDictionary
        let store = MessagingAppStore(defaults: defaults)
        XCTAssertTrue(store.isMessagingApp("custom.chat"))
        XCTAssertEqual(defaults.persistentDomain(forName: suite)! as NSDictionary, before)
    }

    func testExistingV2ListTakesPrecedenceOverLegacyMembership() {
        defaults.set(["custom.current"], forKey: "messagingBundleIDsV2")
        defaults.set(["custom.legacy"], forKey: "messagingBundleIDs")
        let store = MessagingAppStore(defaults: defaults)
        XCTAssertTrue(store.isMessagingApp("custom.current"))
        XCTAssertFalse(store.isMessagingApp("custom.legacy"))
    }

    func testEmptyV2ListDoesNotRestoreLegacyMembership() {
        defaults.set([String](), forKey: "messagingBundleIDsV2")
        defaults.set(["custom.legacy"], forKey: "messagingBundleIDs")
        let store = MessagingAppStore(defaults: defaults)
        XCTAssertFalse(store.isMessagingApp("custom.legacy"))
    }

    func testOldZoneOptOutDoesNotDisableBuiltinBadgesOrChangeSettings() {
        defaults.set(["com.apple.MobileSMS"], forKey: "messagingOptOutBundleIDsV2")
        let before = defaults.persistentDomain(forName: suite)! as NSDictionary
        let store = MessagingAppStore(defaults: defaults)
        XCTAssertTrue(store.isMessagingApp("com.apple.MobileSMS"))
        XCTAssertEqual(defaults.persistentDomain(forName: suite)! as NSDictionary, before)
    }
}
