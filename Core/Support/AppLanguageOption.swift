import Foundation

/// 영어를 기본으로 한국어·일본어 제공. 언어 선택은 다음 실행부터 적용.
enum AppLanguageOption: String, CaseIterable, Equatable, Codable {
    case english = "en"
    case korean = "ko"
    case japanese = "ja"

    /// 제거된 언어를 저장한 기존 설치는 영어로 전환. 시스템 언어는 명시적 선택이 없을 때 사용.
    static func current(appDomainValue: [String]?, effectiveLocalization: String) -> AppLanguageOption {
        if let explicit = appDomainValue?.first, !explicit.isEmpty {
            return option(matching: explicit) ?? .english
        }
        return option(matching: effectiveLocalization) ?? .english
    }

    static func option(matching code: String) -> AppLanguageOption? {
        let language = code.lowercased().replacingOccurrences(of: "_", with: "-").split(separator: "-").first
        return language.flatMap { Self(rawValue: String($0)) }
    }

    /// 번들 로딩 전 이전 언어 선택을 정리해 선택 표시와 실제 번역 일치.
    static func migrateUnsupportedSelection(
        defaults: UserDefaults = .standard,
        domainName: String? = Bundle.main.bundleIdentifier
    ) {
        guard let domainName,
            let saved = defaults.persistentDomain(forName: domainName)?["AppleLanguages"] as? [String],
            let first = saved.first, option(matching: first) == nil
        else { return }
        defaults.set(AppLanguageOption.english.appleLanguagesValue, forKey: "AppleLanguages")
    }

    var appleLanguagesValue: [String] { [rawValue] }
    var localizationIdentifier: String { rawValue }
    var displayName: String {
        switch self {
        case .english: return "English"
        case .korean: return "한국어"
        case .japanese: return "日本語"
        }
    }
}
