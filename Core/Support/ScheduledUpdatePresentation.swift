import Foundation

/// 베타 참여 선택은 테마·일반 구성 초기화와 분리해서 보관.
final class UpdateChannelPreferences {
    private let defaults: UserDefaults
    private let key = "io.github.kimchanhyung98.taskbar.receivesBetaUpdates"

    init(defaults: UserDefaults) {
        self.defaults = defaults
    }

    var receivesBetaUpdates: Bool {
        get { DefaultsValueParsing.strictBooleanValue(defaults.object(forKey: key)) ?? false }
        set { defaults.set(newValue, forKey: key) }
    }

    /// 정식 채널은 Sparkle이 항상 포함하며 beta만 명시적으로 허용.
    var allowedChannels: Set<String> { receivesBetaUpdates ? ["beta"] : [] }
}

/// 배포 번들에 담긴 HTTPS 피드와 Ed25519 공개키가 모두 있을 때만 업데이트 허용.
enum UpdateFeedConfiguration {
    /// Info.plist에서 유효한 HTTPS 피드 주소와 Base64로 인코딩한 32바이트 키를 함께 확인.
    static func feedURL(in info: [String: Any]) -> URL? {
        guard let rawFeed = info["SUFeedURL"] as? String,
            let feed = URL(string: rawFeed),
            feed.scheme?.lowercased() == "https", let host = feed.host, !host.isEmpty,
            let rawKey = info["SUPublicEDKey"] as? String,
            Data(base64Encoded: rawKey)?.count == 32
        else { return nil }
        return feed
    }
}

/// 같은 업데이트는 처음 한 번만 전면에 알리고 이후 자동 확인에서는 상태 메뉴에만 표시.
/// 조용히 알릴 때는 Sparkle 세션을 끝내 다음 예약 확인이 계속 실행되도록 처리.
enum ScheduledUpdatePresentation {
    enum Outcome: Equatable {
        /// 새 버전을 처음 발견하면 업데이트 창을 전면에 표시.
        case announce
        /// 창을 열기 전에 현재 확인을 종료하고 메뉴에만 알림 유지.
        case remindQuietly
        /// 메뉴·설정에서 시작한 수동 확인의 화면 처리는 Sparkle에 위임.
        case deferToSparkle
    }

    /// 사용자가 요청한 확인인지, 해당 앱캐스트 버전을 이미 전면에 표시했는지로 알림 방식 결정.
    static func decide(
        version: String,
        userInitiated: Bool,
        announcedVersion: String?
    ) -> Outcome {
        guard !userInitiated else { return .deferToSparkle }

        if announcedVersion == version { return .remindQuietly }

        return .announce
    }

    /// 설치 대기 버전을 이미 안내하면 같은 창을 반복해서 띄우는 자동 확인을 차단. 수동 확인은 항상 허용.
    static func allowsCheck(
        userInitiated: Bool,
        readyVersion: String?,
        announcedVersion: String?
    ) -> Bool {
        guard !userInitiated, let readyVersion else { return true }
        return readyVersion != announcedVersion
    }
}
