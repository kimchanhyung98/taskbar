import ApplicationServices
import XCTest

final class BrowserMenuCommandTests: XCTestCase {
    private typealias Entry = BrowserMenuCommand.MenuEntry
    private typealias Shortcut = BrowserMenuCommand.Shortcut

    private func entry(_ key: String, _ modifiers: AXMenuItemModifiers = [], enabled: Bool = true) -> Entry {
        Entry(shortcut: Shortcut(key, modifiers), enabled: enabled)
    }

    func testSupportsOnlyVerifiedBrowserBundles() {
        XCTAssertEqual(
            Set(SupportedBrowser.allCases.map(\.rawValue)),
            ["com.apple.Safari", "com.google.Chrome", "org.mozilla.firefox"]
        )
        XCTAssertNil(SupportedBrowser(rawValue: "com.google.Chrome.helper"))
        XCTAssertNil(SupportedBrowser(rawValue: "com.apple.finder"))
    }

    func testNewTabUsesExactCommandModifierEvenWithUppercaseAXCharacter() {
        let entries = [entry("n"), entry("t", .shift), entry("T"), entry("t", .noCommand)]
        for browser in SupportedBrowser.allCases {
            XCTAssertEqual(BrowserMenuCommand.newTab.select(in: entries, browser: browser), .item(2))
        }
    }

    func testFirefoxPrivateWindowDoesNotSelectReopenWindowShortcut() {
        let entries = [entry("T"), entry("N"), entry("N", .shift), entry("P", .shift)]
        XCTAssertEqual(BrowserMenuCommand.newPrivateWindow.select(in: entries, browser: .firefox), .item(3))
        for browser in [SupportedBrowser.safari, .chrome] {
            XCTAssertEqual(BrowserMenuCommand.newPrivateWindow.select(in: entries, browser: browser), .item(2))
        }
    }

    func testSameShortcutOutsideFileMenuIsIgnored() {
        let command = BrowserMenuCommand.newPrivateWindow
        XCTAssertEqual(command.select(in: [entry("n", .shift)], browser: .safari), .otherMenu)
        XCTAssertEqual(command.select(in: [entry("n"), entry("n", .shift)], browser: .safari), .otherMenu)
    }

    func testPrivateWindowUnavailableWhenDisabledMissingOrAmbiguous() {
        let file = [entry("n"), entry("t")]
        let command = BrowserMenuCommand.newPrivateWindow
        for other in [[], [entry("n", .shift, enabled: false)], [entry("n", .shift), entry("N", .shift)]] {
            XCTAssertEqual(command.select(in: file + other, browser: .chrome), .unavailable)
        }
    }

    func testPersonalizedShortcutsOnlyBlockMatchingKeyAndModifiers() {
        let privateWindow = BrowserMenuCommand.newPrivateWindow.shortcut(in: .firefox)
        for assigned in ["@$p", "$@p", "@P"] {
            XCTAssertTrue(privateWindow.matchesUserEquivalent(assigned))
        }
        for assigned in ["@p", "~$@p", "^$@p", "$@n", "P", ""] {
            XCTAssertFalse(privateWindow.matchesUserEquivalent(assigned))
        }
        XCTAssertTrue(BrowserMenuCommand.newTab.shortcut(in: .chrome).matchesUserEquivalent("@t"))
        XCTAssertFalse(BrowserMenuCommand.newTab.shortcut(in: .chrome).matchesUserEquivalent("@T"))
    }
}
