import Foundation
import XCTest

@testable import Taskbar

/// 전용 URLProtocol로 모든 요청을 가로채 실제 분석 서버 없이 동의·응답 경계 검증.
@MainActor
final class PostHogTelemetryTransportTests: XCTestCase {
    private let fixtureToken = "phc_taskbar_transport_fixture"
    private let fixedNow = Date(timeIntervalSince1970: 1_700_000_000.125)

    func testDevelopmentRequiresAnExplicitTestTokenAndReleaseIgnoresIt() throws {
        XCTAssertNil(PostHogTelemetryConfiguration.resolve(environment: [:], isDevelopment: true))
        XCTAssertNil(
            PostHogTelemetryConfiguration.resolve(
                environment: ["TASKBAR_POSTHOG_TOKEN": fixtureToken],
                isDevelopment: true
            )
        )
        let development = try XCTUnwrap(
            PostHogTelemetryConfiguration.resolve(
                environment: ["TASKBAR_POSTHOG_TEST_TOKEN": " \n" + fixtureToken + "\t"],
                isDevelopment: true
            )
        )
        XCTAssertEqual(development.token, fixtureToken)
        let release = try XCTUnwrap(
            PostHogTelemetryConfiguration.resolve(
                environment: ["TASKBAR_POSTHOG_TEST_TOKEN": fixtureToken],
                isDevelopment: false
            )
        )
        // 실패 메시지에도 빌드에 포함된 운영 토큰이 노출되지 않도록 값 비교 결과만 검사.
        XCTAssertTrue(release.token != fixtureToken)
        XCTAssertTrue(release.token.hasPrefix("phc_"))
    }

    func testConfigurationRejectsPersonalTokensAndMalformedProjectTokens() {
        for token in ["", " \n", "phx_personal_fixture", "phc_", "phc_bad-token", "phc_bad token"] {
            XCTAssertNil(PostHogTelemetryConfiguration(token: token))
        }
    }

    func testConfigurationAllowsOnlyHTTPSRootHosts() throws {
        for host in [
            "http://telemetry.invalid", "https://", "https://user@telemetry.invalid",
            "https://user:password@telemetry.invalid", "https://telemetry.invalid/path",
            "https://telemetry.invalid/?secret=1", "https://telemetry.invalid/#fragment",
        ] {
            XCTAssertNil(PostHogTelemetryConfiguration(token: fixtureToken, host: host), host)
        }
        let custom = try XCTUnwrap(
            PostHogTelemetryConfiguration.resolve(
                environment: [
                    "TASKBAR_POSTHOG_TEST_TOKEN": fixtureToken,
                    "TASKBAR_POSTHOG_HOST": " https://telemetry.invalid:8443/ ",
                ],
                isDevelopment: true
            )
        )
        XCTAssertEqual(custom.endpoint.absoluteString, "https://telemetry.invalid:8443/i/v1/analytics/events")
    }

    func testDisabledAndUnconfiguredTransportsNeverCreateSessionsOrRequests() throws {
        let fixture = PostHogTransportFixture()
        defer { fixture.remove() }
        var sessions = 0
        let configured = try makeTransport(
            fixture,
            sessionConfiguration: {
                sessions += 1
                return fixture.sessionConfiguration()
            }
        )
        var configuredResult: TelemetryDelivery?
        configured.send([event()], requestID: UUID(), attempt: 1, createdAt: fixedNow) { configuredResult = $0 }
        XCTAssertEqual(configuredResult, .rejected)
        XCTAssertTrue(configured.isConfigured)

        let unconfigured = PostHogTelemetryTransport(
            configuration: nil,
            sessionConfiguration: {
                sessions += 1
                return fixture.sessionConfiguration()
            }
        )
        unconfigured.setEnabled(true)
        var unconfiguredResult: TelemetryDelivery?
        unconfigured.send([event()], requestID: UUID(), attempt: 1, createdAt: fixedNow) { unconfiguredResult = $0 }
        XCTAssertEqual(unconfiguredResult, .rejected)
        XCTAssertFalse(unconfigured.isConfigured)
        XCTAssertEqual(sessions, 0)
        XCTAssertTrue(fixture.requests.isEmpty)
    }

    func testEnableIsIdempotentAndReenableCreatesANewRestrictedSession() throws {
        let fixture = PostHogTransportFixture()
        defer { fixture.remove() }
        var configurations: [URLSessionConfiguration] = []
        let transport = try makeTransport(
            fixture,
            sessionConfiguration: {
                let configuration = fixture.sessionConfiguration()
                configurations.append(configuration)
                return configuration
            }
        )
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        transport.setEnabled(true)
        XCTAssertEqual(configurations.count, 1)
        let configuration = try XCTUnwrap(configurations.first)
        XCTAssertFalse(configuration.httpShouldSetCookies)
        XCTAssertNil(configuration.httpCookieStorage)
        XCTAssertNil(configuration.urlCredentialStorage)
        XCTAssertNil(configuration.urlCache)
        XCTAssertEqual(configuration.timeoutIntervalForRequest, 10)
        XCTAssertEqual(configuration.timeoutIntervalForResource, 10)
        transport.setEnabled(false)
        transport.setEnabled(true)
        XCTAssertEqual(configurations.count, 2)
        XCTAssertTrue(fixture.requests.isEmpty)
    }

    func testRequestContainsTheExplicitHeadersAndOnlyTheEventPayload() async throws {
        let sent = event()
        let fixture = PostHogTransportFixture(responses: [.http(200, response([sent.id: "ok"]))])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        let requestID = UUID()
        let result = try await delivery(transport, events: [sent], requestID: requestID, attempt: 2)
        XCTAssertEqual(result, .completed(accepted: [sent.id], retry: []))
        let captured = try XCTUnwrap(fixture.requests.first)
        XCTAssertEqual(captured.request.httpMethod, "POST")
        XCTAssertEqual(captured.request.url?.path, "/i/v1/analytics/events")
        let headers = [
            "Authorization": "Bearer " + fixtureToken,
            "Content-Type": "application/json",
            "Accept": "application/json",
            "User-Agent": "taskbar/0.1.0-test",
            "PostHog-Sdk-Info": "taskbar/0.1.0-test",
            "PostHog-Request-Id": requestID.uuidString.lowercased(),
            "PostHog-Attempt": "2",
            "PostHog-Request-Timestamp": "2023-11-14T22:13:20.125Z",
        ]
        for (key, value) in headers {
            XCTAssertEqual(captured.request.value(forHTTPHeaderField: key), value, key)
        }
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: captured.body) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["created_at", "batch"])
        XCTAssertEqual(body["created_at"] as? String, "2023-11-14T22:13:20.125Z")
        let batch = try XCTUnwrap(body["batch"] as? [[String: Any]])
        XCTAssertEqual(batch.count, 1)
        XCTAssertEqual(try canonicalJSON(batch[0]), try canonicalJSON(sent.payload))
    }

    func testEmptyBatchAndInvalidAttemptAreRejectedWithoutRequests() throws {
        let fixture = PostHogTransportFixture()
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        for (events, attempt) in [([], 1), ([event()], 0), ([event()], -1)] {
            var result: TelemetryDelivery?
            transport.send(events, requestID: UUID(), attempt: attempt, createdAt: fixedNow) { result = $0 }
            XCTAssertEqual(result, .rejected)
        }
        XCTAssertTrue(fixture.requests.isEmpty)
    }

    func testOverlappingSendIsRejectedWhileTheFirstRequestIsPending() async throws {
        let fixture = PostHogTransportFixture(responses: [.hold])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        transport.send([event()], requestID: UUID(), attempt: 1, createdAt: fixedNow) { _ in }
        try await waitUntil { fixture.requests.count == 1 }
        var overlap: TelemetryDelivery?
        transport.send([event()], requestID: UUID(), attempt: 1, createdAt: fixedNow) { overlap = $0 }
        XCTAssertEqual(overlap, .rejected)
        XCTAssertEqual(fixture.requests.count, 1)
    }

    func testInvalidEventsAreExcludedBeforeEncodingAndAnInvalidOnlyBatchIsRejected() async throws {
        let valid = event()
        let invalid = event(distinctID: "private@example.invalid")
        let fixture = PostHogTransportFixture(responses: [.http(200, response([valid.id: "ok"]))])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        var invalidOnlyResult: TelemetryDelivery?
        transport.send([invalid], requestID: UUID(), attempt: 1, createdAt: fixedNow) { invalidOnlyResult = $0 }
        XCTAssertEqual(invalidOnlyResult, .rejected)
        XCTAssertTrue(fixture.requests.isEmpty)
        let result = try await delivery(transport, events: [invalid, valid])
        XCTAssertEqual(result, .completed(accepted: [valid.id], retry: []))
        let captured = try XCTUnwrap(fixture.requests.first)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: captured.body) as? [String: Any])
        let batch = try XCTUnwrap(body["batch"] as? [[String: Any]])
        XCTAssertEqual(batch.count, 1)
        XCTAssertEqual(try canonicalJSON(batch[0]), try canonicalJSON(valid.payload))
        XCTAssertFalse(String(decoding: captured.body, as: UTF8.self).contains("private@example.invalid"))
    }

    /// 철회로 발생한 이전 세션의 지연 완료가 새 세션의 결과나 재시도로 전달되지 않도록 확인.
    func testOptOutCancelsInFlightRequestAndReenableIgnoresItsLateCompletion() async throws {
        let next = event()
        let fixture = PostHogTransportFixture(responses: [.hold, .hold])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        let staleCompletion = expectation(description: "철회한 동의 구간의 완료 콜백 차단")
        staleCompletion.isInverted = true
        let revokedRequestID = UUID()
        let currentRequestID = UUID()
        let prematureCompletion = expectation(description: "새 요청 응답 전 이전 세대의 완료가 끼어들지 않음")
        prematureCompletion.isInverted = true
        var releasedCurrentRequest = false
        var currentResults: [TelemetryDelivery] = []
        transport.setEnabled(true)
        transport.send([event()], requestID: revokedRequestID, attempt: 1, createdAt: fixedNow) { _ in
            staleCompletion.fulfill()
        }
        try await waitUntil { fixture.heldRequestIDs.contains(revokedRequestID) }
        transport.setEnabled(false)
        transport.setEnabled(true)
        transport.send([next], requestID: currentRequestID, attempt: 1, createdAt: fixedNow) {
            if !releasedCurrentRequest { prematureCompletion.fulfill() }
            currentResults.append($0)
        }
        try await waitUntil { fixture.stoppedRequestIDs.contains(revokedRequestID) }
        try await waitUntil { fixture.heldRequestIDs.contains(currentRequestID) }
        // 새 응답을 보류한 동안 이전 취소 완료가 새 동의의 콜백을 소비하지 않는지 확인.
        await fulfillment(of: [staleCompletion, prematureCompletion], timeout: 0.1)
        releasedCurrentRequest = true
        XCTAssertTrue(fixture.release(currentRequestID, response: .http(200, response([next.id: "ok"]))))
        try await waitUntil { !currentResults.isEmpty }
        XCTAssertEqual(currentResults, [.completed(accepted: [next.id], retry: [])])
        XCTAssertEqual(fixture.requests.count, 2)
    }

    func testSuccessfulResponseSeparatesAcceptedRetryAndDiscardedEvents() async throws {
        let events = (0..<6).map { _ in event() }
        let body = response([
            events[0].id: "ok", events[1].id: "warning", events[2].id: "retry", events[3].id: "drop",
            events[4].id: "unexpected", UUID(): "retry",
        ])
        let fixture = PostHogTransportFixture(responses: [.http(200, body)])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        let result = try await delivery(transport, events: events)
        XCTAssertEqual(result, .completed(accepted: [events[0].id, events[1].id], retry: [events[2].id]))
    }

    func testPerEventRetriesCarryRetryAfterOnlyWhenRetryEventsRemain() async throws {
        let accepted = event()
        let retry = event()
        let fixture = PostHogTransportFixture(responses: [
            .http(200, response([accepted.id: "ok", retry.id: "retry"]), ["Retry-After": "600"]),
            .http(200, response([accepted.id: "ok", retry.id: "drop"]), ["Retry-After": "600"]),
        ])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        let partial = try await delivery(transport, events: [accepted, retry])
        XCTAssertEqual(partial, .completed(accepted: [accepted.id], retry: [retry.id], retryAfter: 600))
        let terminal = try await delivery(transport, events: [accepted, retry])
        XCTAssertEqual(terminal, .completed(accepted: [accepted.id], retry: []))
    }

    /// 재시도는 같은 요청·발생 시각·이벤트를 유지하고 실제 전송 시각과 시도 횟수만 갱신.
    func testRetryKeepsCreatedAtAndEventPayloadWhileRefreshingRequestTimestamp() async throws {
        let sent = event()
        let requestID = UUID()
        let fixture = PostHogTransportFixture(responses: [
            .http(503, Data()), .http(200, response([sent.id: "ok"])),
        ])
        defer { fixture.remove() }
        var clock = fixedNow
        let transport = try makeTransport(fixture, now: { clock })
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        let firstResult = try await delivery(transport, events: [sent], requestID: requestID, attempt: 1)
        XCTAssertEqual(firstResult, .retry())
        clock = clock.addingTimeInterval(60)
        let secondResult = try await delivery(transport, events: [sent], requestID: requestID, attempt: 2)
        XCTAssertEqual(secondResult, .completed(accepted: [sent.id], retry: []))
        let requests = fixture.requests
        XCTAssertEqual(requests.count, 2)
        let first = try XCTUnwrap(requests.first)
        let second = try XCTUnwrap(requests.last)
        for captured in [first, second] {
            XCTAssertEqual(
                captured.request.value(forHTTPHeaderField: "PostHog-Request-Id"),
                requestID.uuidString.lowercased()
            )
        }
        XCTAssertEqual(first.request.value(forHTTPHeaderField: "PostHog-Attempt"), "1")
        XCTAssertEqual(second.request.value(forHTTPHeaderField: "PostHog-Attempt"), "2")
        XCTAssertEqual(
            first.request.value(forHTTPHeaderField: "PostHog-Request-Timestamp"),
            "2023-11-14T22:13:20.125Z"
        )
        XCTAssertEqual(
            second.request.value(forHTTPHeaderField: "PostHog-Request-Timestamp"),
            "2023-11-14T22:14:20.125Z"
        )
        let firstBody = try XCTUnwrap(JSONSerialization.jsonObject(with: first.body) as? [String: Any])
        let secondBody = try XCTUnwrap(JSONSerialization.jsonObject(with: second.body) as? [String: Any])
        XCTAssertEqual(firstBody["created_at"] as? String, "2023-11-14T22:13:20.125Z")
        XCTAssertEqual(try canonicalJSON(firstBody), try canonicalJSON(secondBody))
    }

    func testHTTPFailuresRetryOnlyTheExplicitTransientStatuses() async throws {
        let statuses = [200, 201, 204, 301, 400, 401, 403, 404, 408, 413, 429, 500, 503, 599]
        let fixture = PostHogTransportFixture(responses: statuses.map { .http($0, Data("{}".utf8)) })
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        for status in statuses {
            let expected: TelemetryDelivery =
                [404, 408, 429].contains(status) || (500..<600).contains(status) ? .retry() : .rejected
            let result = try await delivery(transport, events: [event()])
            XCTAssertEqual(result, expected, "HTTP \(status)")
        }
    }

    func testMalformedSuccessfulResponsesAreRejected() async throws {
        let bodies = ["not JSON", "[]", "{}", "{\"results\":[]}", "{\"results\":{\"bad\":1}}"]
        let fixture = PostHogTransportFixture(responses: bodies.map { .http(200, Data($0.utf8)) })
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        for _ in bodies {
            let result = try await delivery(transport, events: [event()])
            XCTAssertEqual(result, .rejected)
        }
    }

    /// 리다이렉트가 가리킨 다른 호스트로 프로젝트 인증 헤더가 전달되지 않도록 실제 세션 대리자로 확인.
    func testRedirectCannotForwardProjectAuthorizationToAnotherHost() async throws {
        let sent = event()
        let destination = PostHogTransportFixture(responses: [.http(200, response([sent.id: "ok"]))])
        defer { destination.remove() }
        let redirectedURL = try XCTUnwrap(URL(string: destination.host + "/collect"))
        let fixture = PostHogTransportFixture(responses: [.redirect(redirectedURL)])
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        let result = try await delivery(transport, events: [sent])
        XCTAssertEqual(result, .rejected)
        XCTAssertEqual(fixture.requests.count, 1)
        XCTAssertTrue(destination.requests.isEmpty)
    }

    func testNetworkFailuresRetryAndCancellationIsRejected() async throws {
        let codes: [URLError.Code] = [.timedOut, .notConnectedToInternet, .networkConnectionLost, .cancelled]
        let fixture = PostHogTransportFixture(responses: codes.map { .failure($0) })
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        for code in codes {
            let result = try await delivery(transport, events: [event()])
            XCTAssertEqual(result, code == .cancelled ? .rejected : .retry())
        }
    }

    /// 서버가 요구한 대기 시간은 숫자·HTTP 날짜만 허용하고 과거·비정상 값은 무시.
    func testRetryAfterAcceptsDelayAndFutureHTTPDateAndRejectsInvalidValues() async throws {
        let cases: [(String, TimeInterval?)] = [
            ("120", 120), ("0", 0), ("Tue, 14 Nov 2023 22:15:20 GMT", 119.875),
            ("-1", nil), ("nan", nil), ("inf", nil), ("invalid", nil),
            ("Tue, 14 Nov 2023 22:12:20 GMT", nil),
        ]
        let fixture = PostHogTransportFixture(
            responses: cases.map { .http(429, Data(), ["Retry-After": $0.0]) }
        )
        defer { fixture.remove() }
        let transport = try makeTransport(fixture)
        defer { transport.setEnabled(false) }
        transport.setEnabled(true)
        for (_, expected) in cases {
            let result = try await delivery(transport, events: [event()])
            XCTAssertEqual(result, .retry(after: expected))
        }
    }

    private func makeTransport(
        _ fixture: PostHogTransportFixture,
        now: (() -> Date)? = nil,
        sessionConfiguration: (() -> URLSessionConfiguration)? = nil
    ) throws -> PostHogTelemetryTransport {
        let configuration = try XCTUnwrap(
            PostHogTelemetryConfiguration(token: fixtureToken, host: fixture.host)
        )
        return PostHogTelemetryTransport(
            configuration: configuration,
            sessionConfiguration: sessionConfiguration ?? { fixture.sessionConfiguration() },
            now: now ?? { self.fixedNow },
            appVersion: "0.1.0-test"
        )
    }

    private func event(distinctID: String? = nil) -> TelemetryEvent {
        TelemetryEvent(
            id: UUID(),
            timestamp: fixedNow,
            distinctID: distinctID ?? "taskbar:" + UUID().uuidString,
            kind: .diagnostic,
            appVersion: "0.1.0-test",
            osMajorVersion: 12,
            buildChannel: "development",
            day: "2023-11-14",
            diagnostic: .permissionLost,
            count: 1,
            settings: nil
        )
    }

    private func delivery(
        _ transport: PostHogTelemetryTransport,
        events: [TelemetryEvent],
        requestID: UUID = UUID(),
        attempt: Int = 1
    ) async throws -> TelemetryDelivery {
        var result: TelemetryDelivery?
        transport.send(events, requestID: requestID, attempt: attempt, createdAt: fixedNow) { result = $0 }
        try await waitUntil { result != nil }
        return try XCTUnwrap(result)
    }

    /// 필수 완료 조건이 시간 안에 관측되지 않으면 조용히 통과하지 않고 실패.
    private func waitUntil(_ condition: () -> Bool, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(2)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 1_000_000) }
        guard condition() else {
            XCTFail("전송 테스트의 필수 완료 조건을 확인하지 못함", file: file, line: line)
            throw URLError(.timedOut)
        }
    }

    private func response(_ results: [UUID: String]) -> Data {
        let payload = Dictionary(
            uniqueKeysWithValues: results.map { ($0.key.uuidString.lowercased(), ["result": $0.value]) }
        )
        return try! JSONSerialization.data(withJSONObject: ["results": payload])
    }

    private func canonicalJSON(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

/// URLSession 콜백 스레드와 테스트 사이의 요청·취소 기록을 잠금으로 보호.
private final class PostHogTransportFixture: @unchecked Sendable {
    enum Response {
        case http(Int, Data, [String: String] = [:])
        case redirect(URL)
        case failure(URLError.Code)
        case hold
    }

    struct CapturedRequest {
        let request: URLRequest
        let body: Data
    }

    let hostname = "taskbar-telemetry-" + UUID().uuidString.lowercased() + ".invalid"
    var host: String { "https://" + hostname }
    private let lock = NSLock()
    private var remaining: [Response]
    private var captured: [CapturedRequest] = []
    private var stoppedIDs: Set<UUID> = []
    private var held: [UUID: PostHogFixtureURLProtocol] = [:]

    init(responses: [Response] = []) {
        remaining = responses
        PostHogFixtureURLProtocol.register(self)
    }

    var requests: [CapturedRequest] { withLock { captured } }
    var stoppedRequestIDs: Set<UUID> { withLock { stoppedIDs } }
    var heldRequestIDs: Set<UUID> { withLock { Set(held.keys) } }

    func remove() { PostHogFixtureURLProtocol.remove(hostname) }

    func sessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PostHogFixtureURLProtocol.self]
        return configuration
    }

    func start(_ request: URLRequest) -> Response {
        let body = Self.readBody(request)
        return withLock {
            captured.append(CapturedRequest(request: request, body: body))
            return remaining.isEmpty ? .hold : remaining.removeFirst()
        }
    }

    func hold(_ protocolInstance: PostHogFixtureURLProtocol, request: URLRequest) {
        guard let id = Self.requestID(request) else { return }
        withLock { held[id] = protocolInstance }
    }

    /// 요청 ID별로 보류한 응답만 명시적으로 해제해 서로 다른 동의 구간의 완료 순서 재현.
    func release(_ requestID: UUID, response: Response) -> Bool {
        guard let protocolInstance = withLock({ held.removeValue(forKey: requestID) }) else { return false }
        protocolInstance.respond(response)
        return true
    }

    /// 정상 응답 뒤에도 stopLoading이 올 수 있으므로 철회한 대기 요청을 ID로 구분.
    func stopped(_ request: URLRequest) {
        guard let id = Self.requestID(request) else { return }
        withLock {
            held[id] = nil
            _ = stoppedIDs.insert(id)
        }
    }

    private static func requestID(_ request: URLRequest) -> UUID? {
        request.value(forHTTPHeaderField: "PostHog-Request-Id").flatMap(UUID.init(uuidString:))
    }

    private func withLock<T>(_ operation: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return operation()
    }

    private static func readBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let read = stream.read(&buffer, maxLength: buffer.count)
            if read <= 0 { return data }
            data.append(contentsOf: buffer.prefix(read))
        }
    }
}

/// 주입한 세션의 모든 URL을 처리하여 잘못된 호스트도 실제 네트워크로 빠져나가지 않도록 차단.
private final class PostHogFixtureURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var fixtures: [String: PostHogTransportFixture] = [:]
    private let stateLock = NSLock()
    private var fixture: PostHogTransportFixture?

    static func register(_ fixture: PostHogTransportFixture) {
        lock.lock()
        defer { lock.unlock() }
        fixtures[fixture.hostname] = fixture
    }

    static func remove(_ hostname: String) {
        lock.lock()
        defer { lock.unlock() }
        fixtures[hostname] = nil
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let fixture = Self.fixtures[request.url?.host ?? ""]
        Self.lock.unlock()
        guard let fixture else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        stateLock.lock()
        self.fixture = fixture
        stateLock.unlock()
        let response = fixture.start(request)
        if case .hold = response {
            fixture.hold(self, request: request)
        } else {
            respond(response)
        }
    }

    func respond(_ response: PostHogTransportFixture.Response) {
        switch response {
        case let .http(status, body, headers):
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: status,
                httpVersion: "HTTP/1.1",
                headerFields: headers
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case let .failure(code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case let .redirect(url):
            var redirected = request
            redirected.url = url
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 302,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": url.absoluteString]
            )!
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
        case .hold:
            break
        }
    }

    override func stopLoading() {
        stateLock.lock()
        let fixture = self.fixture
        self.fixture = nil
        stateLock.unlock()
        fixture?.stopped(request)
    }
}
