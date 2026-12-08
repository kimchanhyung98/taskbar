import XCTest

final class FinderTaskbarPolicyTests: XCTestCase {

    func testIsFinderMatchesOnlyFinder() {
        XCTAssertTrue(FinderTaskbarPolicy.isFinder("com.apple.finder"))
        XCTAssertFalse(FinderTaskbarPolicy.isFinder("com.apple.finder.helper"))
        XCTAssertFalse(FinderTaskbarPolicy.isFinder(nil))
        XCTAssertFalse(FinderTaskbarPolicy.isFinder(""))
    }

    func testAppLevelEntryFollowsKept() {
        XCTAssertTrue(FinderTaskbarPolicy.showsAppLevelEntry(isKept: true))
        XCTAssertFalse(FinderTaskbarPolicy.showsAppLevelEntry(isKept: false))
    }

}
