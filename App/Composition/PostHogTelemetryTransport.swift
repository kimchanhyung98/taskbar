import Foundation

/// 서버가 받은 항목과 같은 동의 구간에서 다시 보낼 항목을 구분.
enum TelemetryDelivery: Equatable, Sendable {
    case completed(accepted: Set<UUID>, retry: Set<UUID>, retryAfter: TimeInterval? = nil)
    case retry(after: TimeInterval? = nil)
    case rejected
}

/// 사용자 동의와 요청 수명을 소유하며 집계·재시도 정책은 호출자에게 위임.
@MainActor
protocol TelemetryTransport: AnyObject {
    var isConfigured: Bool { get }
    func setEnabled(_ enabled: Bool)
    func send(
        _ events: [TelemetryEvent],
        requestID: UUID,
        attempt: Int,
        createdAt: Date,
        completion: @escaping @MainActor (TelemetryDelivery) -> Void
    )
}

/// 개인 API 키를 거부하고 개발 빌드의 운영 프로젝트 전송을 기본 차단.
struct PostHogTelemetryConfiguration: Equatable, Sendable {
    let token: String
    let endpoint: URL

    private static let bakedToken = "phc_tRD4fSrpb2bgA3xYLqCkLsZ9YSGQckuKNB5BBnRm7DCL"
    private static let defaultHost = "https://us.i.posthog.com"

    static var current: Self? {
        #if DEBUG
        let isDevelopment = true
        #else
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let isDevelopment = version.localizedCaseInsensitiveContains("dev")
        #endif
        return resolve(environment: ProcessInfo.processInfo.environment, isDevelopment: isDevelopment)
    }

    /// 개발은 명시한 테스트 토큰, 릴리스는 공용 프로젝트의 쓰기 전용 토큰 사용.
    static func resolve(environment: [String: String], isDevelopment: Bool) -> Self? {
        let token: String
        if isDevelopment {
            guard let supplied = environment["TASKBAR_POSTHOG_TEST_TOKEN"] else { return nil }
            token = supplied
        } else {
            token = bakedToken
        }
        return Self(token: token, host: environment["TASKBAR_POSTHOG_HOST"] ?? defaultHost)
    }

    /// 명시한 사용자 정의 호스트도 HTTPS 루트만 허용하고 리다이렉트는 전송 계층에서 차단.
    init?(token: String, host: String = Self.defaultHost) {
        let token = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.range(of: #"^phc_[A-Za-z0-9_]+$"#, options: .regularExpression) != nil,
            var components = URLComponents(string: host.trimmingCharacters(in: .whitespacesAndNewlines)),
            components.scheme?.lowercased() == "https",
            let hostname = components.host, !hostname.isEmpty,
            components.user == nil, components.password == nil,
            components.query == nil, components.fragment == nil,
            components.path.isEmpty || components.path == "/"
        else { return nil }
        components.path = "/i/v1/analytics/events"
        guard let endpoint = components.url else { return nil }
        self.token = token
        self.endpoint = endpoint
    }
}

/// 동의한 동안만 전용 세션을 만들고 철회한 요청의 응답·재시도 전달 차단.
@MainActor
final class PostHogTelemetryTransport: TelemetryTransport {
    private let configuration: PostHogTelemetryConfiguration?
    private let sessionConfiguration: () -> URLSessionConfiguration
    private let now: () -> Date
    private let appVersion: String
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var completion: (@MainActor (TelemetryDelivery) -> Void)?
    private var enabled = false
    private var generation: UInt64 = 0

    var isConfigured: Bool { configuration != nil }

    init(
        configuration: PostHogTelemetryConfiguration? = .current,
        sessionConfiguration: @escaping () -> URLSessionConfiguration = { .ephemeral },
        now: @escaping () -> Date = Date.init,
        appVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            ?? "unknown"
    ) {
        self.configuration = configuration
        self.sessionConfiguration = sessionConfiguration
        self.now = now
        self.appVersion =
            appVersion.range(of: #"^[A-Za-z0-9][A-Za-z0-9._+-]{0,79}$"#, options: .regularExpression) != nil
            ? appVersion : "unknown"
    }

    deinit {
        session?.invalidateAndCancel()
    }

    /// 매 동의 구간에 새 세션 사용. 철회 시 먼저 세대를 바꿔 늦은 완료 콜백 무효화.
    func setEnabled(_ enabled: Bool) {
        let enabled = enabled && isConfigured
        guard self.enabled != enabled else { return }
        generation &+= 1
        self.enabled = enabled
        if enabled {
            let configuration = sessionConfiguration()
            configuration.httpShouldSetCookies = false
            configuration.httpCookieStorage = nil
            configuration.urlCredentialStorage = nil
            configuration.urlCache = nil
            configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
            configuration.timeoutIntervalForRequest = 10
            configuration.timeoutIntervalForResource = 10
            session = URLSession(
                configuration: configuration,
                delegate: PostHogNoRedirectDelegate(),
                delegateQueue: nil
            )
        } else {
            task?.cancel()
            task = nil
            completion = nil
            session?.invalidateAndCancel()
            session = nil
        }
    }

    /// 동의 확인과 요청 시작 사이에 중단점을 두지 않아 철회 뒤 새 요청이 시작되는 경합 방지.
    func send(
        _ events: [TelemetryEvent],
        requestID: UUID,
        attempt: Int,
        createdAt: Date,
        completion: @escaping @MainActor (TelemetryDelivery) -> Void
    ) {
        let events = events.filter(\.isValid)
        guard enabled, let configuration, let session, task == nil, !events.isEmpty, attempt > 0,
            createdAt.timeIntervalSince1970.isFinite
        else {
            completion(.rejected)
            return
        }
        let timestamp = Self.timestamp(now())
        guard
            let body = try? JSONSerialization.data(withJSONObject: [
                "created_at": Self.timestamp(createdAt), "batch": events.map(\.payload),
            ])
        else {
            completion(.rejected)
            return
        }
        var request = URLRequest(url: configuration.endpoint, timeoutInterval: 10)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer " + configuration.token, forHTTPHeaderField: "Authorization")
        request.setValue("taskbar/" + appVersion, forHTTPHeaderField: "User-Agent")
        request.setValue("taskbar/" + appVersion, forHTTPHeaderField: "PostHog-Sdk-Info")
        request.setValue(requestID.uuidString.lowercased(), forHTTPHeaderField: "PostHog-Request-Id")
        request.setValue(String(attempt), forHTTPHeaderField: "PostHog-Attempt")
        request.setValue(timestamp, forHTTPHeaderField: "PostHog-Request-Timestamp")
        let expectedGeneration = generation
        let eventIDs = Set(events.map(\.id))
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            Task { @MainActor [weak self] in
                guard let self, self.enabled, self.generation == expectedGeneration else { return }
                let result = Self.delivery(
                    data: data,
                    response: response,
                    error: error,
                    eventIDs: eventIDs,
                    now: self.now()
                )
                let completion = self.completion
                self.task = nil
                self.completion = nil
                completion?(result)
            }
        }
        self.completion = completion
        self.task = task
        task.resume()
    }

    /// 200 응답도 이벤트별 결과를 판정. 실패 응답의 원문은 저장하거나 기록하지 않음.
    nonisolated private static func delivery(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        eventIDs: Set<UUID>,
        now: Date
    ) -> TelemetryDelivery {
        if let error {
            return (error as? URLError)?.code == .cancelled ? .rejected : .retry()
        }
        guard let response = response as? HTTPURLResponse else { return .rejected }
        if [404, 408, 429].contains(response.statusCode) || (500..<600).contains(response.statusCode) {
            return .retry(after: retryDelay(response: response, now: now))
        }
        guard response.statusCode == 200,
            let data,
            let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let results = json["results"] as? [String: [String: Any]]
        else { return .rejected }
        var accepted: Set<UUID> = []
        var retry: Set<UUID> = []
        for id in eventIDs {
            switch results[id.uuidString.lowercased()]?["result"] as? String {
            case "ok", "warning": accepted.insert(id)
            case "retry": retry.insert(id)
            default: break
            }
        }
        return .completed(
            accepted: accepted,
            retry: retry,
            retryAfter: retry.isEmpty ? nil : retryDelay(response: response, now: now)
        )
    }

    /// 서버가 지정한 재시도 시각을 상대 시간으로 전달. 잘못된 값은 호출자의 기본 지연 사용.
    nonisolated private static func retryDelay(response: HTTPURLResponse, now: Date) -> TimeInterval? {
        guard
            let raw = response.value(forHTTPHeaderField: "Retry-After")?.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        if let seconds = TimeInterval(raw) { return seconds.isFinite && seconds >= 0 ? seconds : nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss z"
        guard let date = formatter.date(from: raw) else { return nil }
        let seconds = date.timeIntervalSince(now)
        return seconds.isFinite && seconds >= 0 ? seconds : nil
    }

    nonisolated private static func timestamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }
}

/// 프로젝트 토큰이 다른 주소로 전달되지 않도록 모든 리다이렉트 거부.
private final class PostHogNoRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
