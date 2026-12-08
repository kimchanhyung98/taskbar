import Foundation

/// 앱 식별자와 구분해 창 관측과 플랫폼 요청을 연결하는 키.
struct WindowID: Hashable, Codable, Sendable {
    let rawValue: String
}

/// 여러 창을 같은 앱으로 묶는 키.
struct AppID: Hashable, Codable, Sendable {
    let rawValue: String
}
