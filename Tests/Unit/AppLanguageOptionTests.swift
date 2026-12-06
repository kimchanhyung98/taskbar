import XCTest

@testable import Taskbar

final class AppLanguageOptionTests: XCTestCase {
    func testOnlyEnglishKoreanAndJapaneseAreSupported() {
        XCTAssertEqual(AppLanguageOption.allCases.map(\.localizationIdentifier), ["en", "ko", "ja"])
        XCTAssertEqual(AppLanguageOption.korean.displayName, "한국어")
        XCTAssertEqual(AppLanguageOption.japanese.displayName, "日本語")
        for code in ["ko-KR", "ko_KR", "KO"] { XCTAssertEqual(AppLanguageOption.option(matching: code), .korean) }
        for code in ["ja", "ja-JP", "ja_JP"] { XCTAssertEqual(AppLanguageOption.option(matching: code), .japanese) }
        for code in ["de", "zh-Hans", "fr", "hi", "enough", ""] {
            XCTAssertNil(AppLanguageOption.option(matching: code))
        }
    }

    func testExplicitLanguageOverridesSystemAndRemovedLanguagesUseEnglish() {
        XCTAssertEqual(AppLanguageOption.current(appDomainValue: ["ja"], effectiveLocalization: "ko"), .japanese)
        XCTAssertEqual(AppLanguageOption.current(appDomainValue: ["de"], effectiveLocalization: "ko"), .english)
        XCTAssertEqual(AppLanguageOption.current(appDomainValue: nil, effectiveLocalization: "ko-KR"), .korean)
        XCTAssertEqual(AppLanguageOption.current(appDomainValue: [], effectiveLocalization: "fr"), .english)
    }

    func testMigrationDoesNotOverrideSupportedOrSystemLanguage() throws {
        let suite = "AppLanguageOptionTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        AppLanguageOption.migrateUnsupportedSelection(defaults: defaults, domainName: suite)
        XCTAssertNil(defaults.persistentDomain(forName: suite)?["AppleLanguages"])
        defaults.set(["ja-JP"], forKey: "AppleLanguages")
        AppLanguageOption.migrateUnsupportedSelection(defaults: defaults, domainName: suite)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["ja-JP"])
        defaults.set(["de", "ko"], forKey: "AppleLanguages")
        AppLanguageOption.migrateUnsupportedSelection(defaults: defaults, domainName: suite)
        XCTAssertEqual(defaults.stringArray(forKey: "AppleLanguages"), ["en"])
    }
}
