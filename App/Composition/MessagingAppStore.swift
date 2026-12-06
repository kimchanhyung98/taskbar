import AppKit
import Foundation

/// 기존 메신저 배지 분류. 저장된 사용자 목록은 읽기만 하며 앱 배치에는 사용하지 않음.
@MainActor
final class MessagingAppStore {
    private let bundleIDs: Set<String>

    /// Built-in messaging app whitelist. Wrong/stale IDs are harmless (they never
    /// match a running app); the social-networking category check below catches
    /// messengers this list misses.
    static let builtinMessagingIDs: Set<String> = [
        "com.tencent.xinWeChat",  // 微信
        "com.tencent.qq",  // QQ
        "com.tencent.WeWorkMac",  // 企业微信
        "com.alibaba.DingTalkMac",  // 钉钉
        "com.electron.lark",  // 飞书 / Lark
        "com.apple.MobileSMS",  // 信息（iMessage）
        "ru.keepcoder.Telegram",  // Telegram（Mac App Store 原生版）
        "org.telegram.desktop",  // Telegram Desktop
        "net.whatsapp.WhatsApp",  // WhatsApp
        "com.tinyspeck.slackmacgap",  // Slack
        "com.hnc.Discord",  // Discord
        "org.whispersystems.signal-desktop",  // Signal
        "jp.naver.line.mac",  // LINE
        "com.skype.skype",  // Skype
        "com.microsoft.teams2",  // Microsoft Teams（新版）
        "com.microsoft.teams",  // Microsoft Teams（旧版）
        "com.kakao.KakaoTalkMac",  // KakaoTalk
        "com.facebook.archon",  // Facebook Messenger
        "Mattermost.Desktop",  // Mattermost
        "chat.rocket",  // Rocket.Chat
        "im.riot.app",  // Element
        "com.viber.osx",  // Viber
    ]

    init(defaults: UserDefaults = .standard) {
        let key =
            defaults.object(forKey: "messagingBundleIDsV2") != nil
            ? "messagingBundleIDsV2" : "messagingBundleIDs"
        bundleIDs = Set(defaults.stringArray(forKey: key) ?? [])
    }

    func isMessagingApp(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        return bundleIDs.contains(id)
            || Self.builtinMessagingIDs.contains(id)
            || Self.isSocialCategory(id)
    }

    // MARK: - Category signal

    private static var socialCategoryCache: [String: Bool] = [:]

    private static func isSocialCategory(_ id: String) -> Bool {
        if let cached = socialCategoryCache[id] { return cached }
        var result = false
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
            let category = Bundle(url: url)?.infoDictionary?["LSApplicationCategoryType"] as? String
        {
            result = category == "public.app-category.social-networking"
        }
        socialCategoryCache[id] = result
        return result
    }
}
