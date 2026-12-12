import XCTest
@testable import V2EX

final class TokenReadTests: XCTestCase {
    private func client(_ handler: @escaping (URLRequest) throws -> TokenReadProtocol.Response) -> V2EXClient {
        TokenReadProtocol.prepare(handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TokenReadProtocol.self]
        configuration.httpCookieStorage = nil
        let session = URLSession(configuration: configuration)
        return V2EXClient(webSession: session, apiSession: session)
    }

    private static func member(_ username: String = "tester", wrapped: Bool = false) -> String {
        let body = "{\"id\":1,\"username\":\"\(username)\"}"
        return wrapped ? "{\"success\":true,\"result\":\(body)}" : body
    }

    private static func replies(_ ids: [Int], wrapped: Bool = false) -> String {
        let body = "[" + ids.map { "{\"id\":\($0),\"content\":\"reply \($0)\"}" }.joined(separator: ",") + "]"
        return wrapped ? "{\"success\":true,\"result\":\(body)}" : body
    }

    private static func page(_ request: URLRequest) -> Int {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
        return Int(items?.first { $0.name == "p" }?.value ?? "1") ?? 1
    }

    override func tearDown() -> Void {
        TokenReadProtocol.prepare { _ in throw URLError(.unsupportedURL) }
        super.tearDown()
    }

    func testMissingTokenDoesNotSendRequest() async -> Void {
        let api = client { _ in XCTFail("Empty token must not reach transport"); return .init(status: 200, body: "{}") }
        do {
            _ = try await api.currentMember(token: "")
            XCTFail("Expected missing token")
        } catch {
            guard case V2EXError.needsToken = error else { return XCTFail("Wrong error: \(error)") }
        }
        XCTAssertTrue(TokenReadProtocol.requests.isEmpty)
    }

    func testRejectedTokenExplainsRegenerationButForbiddenDoesNotAssumeExpiration() async -> Void {
        for status in [401, 403] {
            let api = client { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-token")
                return .init(status: status, body: "private-response-marker")
            }
            do {
                _ = try await api.currentMember(token: "fixture-token")
                XCTFail("Expected rejection")
            } catch {
                if status == 401 {
                    guard case V2EXError.tokenRejected = error else { return XCTFail("Wrong error") }
                    XCTAssertTrue(error.localizedDescription.contains("已失效"))
                    XCTAssertTrue(error.localizedDescription.contains("重新生成"))
                } else {
                    guard case V2EXError.tokenAccessDenied = error else { return XCTFail("Wrong error") }
                    XCTAssertFalse(error.localizedDescription.contains("已失效"))
                }
                XCTAssertFalse(error.localizedDescription.contains("private-response-marker"))
                XCTAssertFalse(error.localizedDescription.contains("fixture-token"))
            }
        }
    }

    func testPublicRejectionsNeverAskForToken() async -> Void {
        for status in [401, 403, 500] {
            let api = client { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
                return .init(status: status, body: "{}")
            }
            do {
                _ = try await api.member(username: "tester")
                XCTFail("Expected HTTP failure")
            } catch {
                guard case V2EXError.badStatus(let actual) = error else { return XCTFail("Wrong error") }
                XCTAssertEqual(actual, status)
                XCTAssertFalse(error.localizedDescription.contains("Token"))
            }
        }
    }

    func testRateLimitRetainsItsOwnClassification() async -> Void {
        let api = client { _ in .init(status: 429, body: "{}") }
        do {
            _ = try await api.currentMember(token: "fixture-token")
            XCTFail("Expected rate limit")
        } catch {
            guard case V2EXError.rateLimited = error else { return XCTFail("Wrong error") }
        }
    }

    func testFailedEnvelopesIgnoreResultAndDoNotEchoServerMessages() async -> Void {
        for result in [Self.member(), "42", "\"private-response-marker\""] {
            let api = client { _ in
                .init(status: 200, body: "{\"success\":false,\"message\":\"private-response-marker\",\"result\":\(result)}")
            }
            do {
                _ = try await api.currentMember(token: "fixture-token")
                XCTFail("False envelope must fail")
            } catch {
                guard case V2EXError.apiRejected = error else { return XCTFail("Wrong error: \(error)") }
                XCTAssertFalse(error.localizedDescription.contains("private-response-marker"))
            }
        }
    }

    func testMalformedAndMissingPayloadsNeverEchoResponse() async -> Void {
        for body in ["private-response-marker", "{\"success\":true,\"message\":\"private-response-marker\"}",
                     "{\"success\":true,\"result\":{\"username\":42,\"secret\":\"private-response-marker\"}}"] {
            let api = client { _ in .init(status: 200, body: body) }
            do {
                _ = try await api.currentMember(token: "fixture-token")
                XCTFail("Expected decoding failure")
            } catch {
                guard case V2EXError.decoding = error else { return XCTFail("Wrong error") }
                XCTAssertFalse(error.localizedDescription.contains("private-response-marker"))
            }
        }
    }

    func testEnvelopeWithoutSuccessRemainsCompatible() async throws -> Void {
        let api = client { _ in .init(status: 200, body: "{\"result\":\(Self.member())}") }
        let member = try await api.currentMember(token: "fixture-token")
        XCTAssertEqual(member.username, "tester")
    }

    @MainActor
    func testProfileFallsBackAndKeepsExpiredTokenWarning() async -> Void {
        let api = client { request in
            if request.url!.path == "/api/v2/member" { return .init(status: 401, body: "{}") }
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            if request.url!.path == "/api/members/show.json" {
                XCTAssertTrue(request.url!.absoluteString.contains("username=web-user"))
                return .init(status: 200, body: Self.member("web-user"))
            }
            return .init(status: 200, body: "[]")
        }
        let model = ProfileViewModel(client: api)
        await model.load(token: "expired", sessionUsername: "web-user")
        XCTAssertEqual(model.member?.username, "web-user")
        XCTAssertTrue(model.usesPublicProfile)
        XCTAssertFalse(model.loadFailed)
        XCTAssertTrue(model.warning?.contains("已失效") == true)
        XCTAssertTrue(model.warning?.contains("重新生成") == true)
        XCTAssertEqual(TokenReadProtocol.requests.count, 3)
    }

    @MainActor
    func testFreshTokenClearsWarningAndUsesTokenAccount() async -> Void {
        let api = client { request in
            if request.url!.path == "/api/v2/member" {
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer expired" { return .init(status: 401, body: "{}") }
                return .init(status: 200, body: Self.member("token-user", wrapped: true))
            }
            if request.url!.path == "/api/members/show.json" { return .init(status: 200, body: Self.member("web-user")) }
            return .init(status: 200, body: "[]")
        }
        let model = ProfileViewModel(client: api)
        await model.load(token: "expired", sessionUsername: "web-user")
        XCTAssertNotNil(model.warning)
        await model.load(token: "fresh", sessionUsername: "web-user")
        XCTAssertEqual(model.member?.username, "token-user")
        XCTAssertFalse(model.usesPublicProfile)
        XCTAssertNil(model.warning)
    }

    @MainActor
    func testProfileNoUsernameDoesNotAttemptFallbackAndDoubleFailureIsExplicit() async -> Void {
        for username in ["", "web-user"] {
            let api = client { request in .init(status: request.url!.path == "/api/v2/member" ? 401 : 503, body: "{}") }
            let model = ProfileViewModel(client: api)
            await model.load(token: "expired", sessionUsername: username)
            XCTAssertNil(model.member)
            XCTAssertTrue(model.loadFailed)
            XCTAssertTrue(model.warning?.contains("重新生成") == true)
            XCTAssertEqual(TokenReadProtocol.requests.count, username.isEmpty ? 1 : 2)
            if !username.isEmpty { XCTAssertTrue(model.warning?.contains("503") == true) }
        }
    }

    @MainActor
    func testProfileSameIdentityRefreshFailureKeepsDataAndLogoutClearsIt() async -> Void {
        let api = client { request in
            if request.url!.path == "/api/v2/member" {
                let attempts = TokenReadProtocol.requests.filter { $0.url!.path == "/api/v2/member" }.count
                return attempts == 1 ? .init(status: 200, body: Self.member(wrapped: true)) : .init(status: 401, body: "{}")
            }
            return .init(status: 200, body: "[]")
        }
        let model = ProfileViewModel(client: api)
        await model.load(token: "fixture", sessionUsername: "")
        await model.load(token: "fixture", sessionUsername: "")
        XCTAssertEqual(model.member?.username, "tester")
        XCTAssertTrue(model.warning?.contains("已失效") == true)
        await model.load(token: "", sessionUsername: "")
        XCTAssertNil(model.member)
        XCTAssertNil(model.warning)
        XCTAssertTrue(model.recentTopics.isEmpty)
    }

    @MainActor
    func testLateProfileResponseCannotReplaceNewAccount() async -> Void {
        let started = expectation(description: "Old request started")
        let api = client { request in
            if request.url!.path == "/api/v2/member" {
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer old" {
                    started.fulfill()
                    return .init(status: 200, body: Self.member("old", wrapped: true), delay: 0.15)
                }
                return .init(status: 200, body: Self.member("new", wrapped: true))
            }
            return .init(status: 200, body: "[]")
        }
        let model = ProfileViewModel(client: api)
        let old = Task { await model.load(token: "old", sessionUsername: "") }
        await fulfillment(of: [started], timeout: 2)
        await model.load(token: "new", sessionUsername: "")
        await old.value
        XCTAssertEqual(model.member?.username, "new")
        XCTAssertFalse(model.isLoading)
        XCTAssertNil(model.warning)
    }

    @MainActor
    func testCancelledProfileDoesNotFallbackOrShowError() async -> Void {
        let api = client { _ in throw URLError(.cancelled) }
        let model = ProfileViewModel(client: api)
        await model.load(token: "fixture", sessionUsername: "web-user")
        XCTAssertEqual(TokenReadProtocol.requests.count, 1)
        XCTAssertNil(model.warning)
        XCTAssertFalse(model.loadFailed)
    }

    func testReplyPaginationSortsDeduplicatesAndCompletes() async throws -> Void {
        let api = client { request in
            let ids = Self.page(request) == 1 ? Array((1...20).reversed()) : [21, 21]
            return .init(status: 200, body: Self.replies(ids, wrapped: true))
        }
        let result = try await api.readReplies(topicID: 123, expectedCount: 21, token: "fixture")
        XCTAssertEqual(result.replies.map(\.id), Array(1...21))
        XCTAssertNil(result.warning)
        XCTAssertTrue(result.isComplete)
    }

    func testFirstPageRejectionFallsBackOnlyOnceWithoutAuthorization() async throws -> Void {
        let api = client { request in
            XCTAssertEqual(request.httpMethod, "GET")
            if request.url!.path.contains("/api/v2/") { return .init(status: 401, body: "{}") }
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            return .init(status: 200, body: Self.replies([1, 2]))
        }
        let result = try await api.readReplies(topicID: 123, expectedCount: 100, token: "expired")
        XCTAssertEqual(result.replies.map(\.id), [1, 2])
        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.warning?.contains("重新生成") == true)
        XCTAssertEqual(TokenReadProtocol.requests.count, 2)
    }

    func testMissingMiddlePageDoesNotRenumberLaterRepliesOrDiscardLongerCache() async throws -> Void {
        let api = client { request in
            guard request.url!.path.contains("/api/v2/") else { return .init(status: 200, body: "[]") }
            switch Self.page(request) {
            case 1: return .init(status: 200, body: Self.replies(Array(1...20), wrapped: true))
            case 2: return .init(status: 503, body: "{}")
            default: return .init(status: 200, body: Self.replies(Array(41...60), wrapped: true))
            }
        }
        let result = try await api.readReplies(topicID: 123, expectedCount: 60, token: "fixture")
        XCTAssertEqual(result.replies.map(\.id), Array(1...20))
        XCTAssertFalse(result.isComplete)
        let cached = (1...60).map { V2Reply(id: $0, content: "cached") }
        XCTAssertEqual(result.keepingMoreComplete(cached), cached)
        XCTAssertNotNil(result.warning)
    }

    func testFailedPublicFallbackRetainsContinuousPrefix() async throws -> Void {
        let api = client { request in
            if request.url!.path.contains("/api/v2/"), Self.page(request) == 1 {
                return .init(status: 200, body: Self.replies(Array(1...20), wrapped: true))
            }
            return .init(status: 403, body: "{}")
        }
        let result = try await api.readReplies(topicID: 123, expectedCount: 21, token: "fixture")
        XCTAssertEqual(result.replies.count, 20)
        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.warning?.contains("公开回复读取也失败") == true)
    }

    func testEmptyFallbackAndPublicShortResultRemainIncomplete() async throws -> Void {
        for token in ["expired", ""] {
            let api = client { request in
                .init(status: request.url!.path.contains("/api/v2/") ? 401 : 200, body: "[]")
            }
            let result = try await api.readReplies(topicID: 123, expectedCount: 5, token: token)
            XCTAssertTrue(result.replies.isEmpty)
            XCTAssertFalse(result.isComplete)
            XCTAssertNotNil(result.warning)
        }
    }

    func testPaginationCapIsNotComplete() async throws -> Void {
        let api = client { request in
            let start = (Self.page(request) - 1) * 20 + 1
            return .init(status: 200, body: Self.replies(Array(start..<(start + 20)), wrapped: true))
        }
        let result = try await api.readReplies(topicID: 123, expectedCount: 401, token: "fixture")
        XCTAssertEqual(result.replies.count, 400)
        XCTAssertFalse(result.isComplete)
        XCTAssertTrue(result.warning?.contains("400") == true)
        XCTAssertEqual(TokenReadProtocol.requests.count, 20)
    }

    func testCancelledReadAndTopicDoNotFallback() async -> Void {
        let api = client { _ in throw URLError(.cancelled) }
        do {
            _ = try await api.readReplies(topicID: 123, expectedCount: 30, token: "fixture")
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error.isCancellation) }
        XCTAssertEqual(TokenReadProtocol.requests.count, 1)
        do {
            _ = try await api.topic(id: 123, token: "fixture")
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error.isCancellation) }
        XCTAssertEqual(TokenReadProtocol.requests.count, 2)
    }

    #if SWIFT_PACKAGE
    @MainActor
    func testTopicModelKeepsLongerCacheAndDoesNotSaveDegradedExtras() async -> Void {
        let api = client { request in
            switch request.url!.path {
            case "/api/v2/topics/123", "/api/v2/topics/123/replies":
                return .init(status: 401, body: "{}")
            case "/api/topics/show.json":
                return .init(status: 200, body: "[{\"id\":123,\"title\":\"topic\",\"replies\":1}]")
            case "/api/replies/show.json":
                return .init(status: 200, body: Self.replies([1]))
            default:
                return .init(status: 200, body: "<div class='topic_content'>body</div><div class='topic_append'><span class='fade'>Supplement 1</span>extra</div>")
            }
        }
        let cache = TopicDetailCacheStore()
        cache.save(topic: V2Topic(id: 123, title: "topic", replies: 3),
                   replies: (1...3).map { V2Reply(id: $0, content: "cached") }, appends: [], topicViews: nil)
        let originalDate = cache.snapshot(for: 123)?.savedAt
        let model = TopicDetailViewModel(client: api)
        await model.load(id: 123, token: "expired", cookie: "", cache: cache, offline: OfflineStore())
        XCTAssertEqual(model.replies.map(\.id), [1, 2, 3])
        XCTAssertTrue(model.repliesErrorMessage?.contains("重新生成") == true)
        XCTAssertEqual(cache.saveCount, 1)
        XCTAssertEqual(cache.snapshot(for: 123)?.savedAt, originalDate)
    }

    @MainActor
    func testTopicModelNewTokenRecoversAndClearsReadWarning() async -> Void {
        let api = client { request in
            if request.url!.path == "/api/v2/topics/123" {
                return .init(status: 200, body: "{\"success\":true,\"result\":{\"id\":123,\"title\":\"topic\",\"replies\":1}}")
            }
            if request.url!.path == "/api/v2/topics/123/replies" {
                if request.value(forHTTPHeaderField: "Authorization") == "Bearer expired" { return .init(status: 401, body: "{}") }
                return .init(status: 200, body: Self.replies([1], wrapped: true))
            }
            if request.url!.path == "/api/replies/show.json" { return .init(status: 200, body: "[]") }
            return .init(status: 503, body: "")
        }
        let cache = TopicDetailCacheStore()
        let model = TopicDetailViewModel(client: api)
        await model.load(id: 123, token: "expired", cookie: "", cache: cache, offline: OfflineStore())
        XCTAssertNotNil(model.repliesErrorMessage)
        XCTAssertEqual(cache.saveCount, 0)
        await model.load(id: 123, token: "fresh", cookie: "", cache: cache, offline: OfflineStore())
        XCTAssertNil(model.repliesErrorMessage)
        XCTAssertEqual(model.replies.map(\.id), [1])
        XCTAssertEqual(cache.saveCount, 1)
    }
    #endif

    @MainActor
    func testTaskCancellationStopsDelayedProfileWithoutFallback() async -> Void {
        let started = expectation(description: "Request started")
        let api = client { _ in
            started.fulfill()
            return .init(status: 200, body: Self.member(wrapped: true), delay: 0.2)
        }
        let model = ProfileViewModel(client: api)
        let task = Task { await model.load(token: "fixture", sessionUsername: "web-user") }
        await fulfillment(of: [started], timeout: 2)
        task.cancel()
        await task.value
        XCTAssertNil(model.member)
        XCTAssertNil(model.warning)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(TokenReadProtocol.requests.count, 1)
    }

    func testSuccessfulSubmissionThenRejectedReadNeverResubmits() async throws -> Void {
        let form = "<form method='post' action='/t/123'><textarea name='content'></textarea><input name='once' value='123'></form>"
        let record = "<div id='r_1' class='cell'><a href='/member/tester'>tester</a><div class='reply_content'>posted reply</div></div>"
        let api = client { request in
            if request.url!.path == "/t/123" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "A=fixture")
                return .init(status: 200, body: request.httpMethod == "POST" ? record : form)
            }
            if request.url!.path.contains("/api/v2/") { return .init(status: 401, body: "{}") }
            return .init(status: 200, body: "[]")
        }
        try await api.reply(topicID: 123, content: "posted reply", cookie: "A=fixture", username: "tester")
        for _ in 0..<2 {
            let result = try await api.readReplies(topicID: 123, expectedCount: 1, token: "expired")
            XCTAssertTrue(result.warning?.contains("重新生成") == true)
            XCTAssertFalse(result.isComplete)
        }
        XCTAssertEqual(TokenReadProtocol.requests.filter { $0.httpMethod == "POST" }.count, 1)
        XCTAssertTrue(TokenReadProtocol.requests.filter { $0.url!.path.contains("/api/") }.allSatisfy { $0.httpMethod == "GET" })
    }
}

private final class TokenReadProtocol: URLProtocol {
    struct Response {
        let status: Int
        let body: String
        var delay: TimeInterval = 0
    }

    private static let lock = NSLock()
    private static var handler: ((URLRequest) throws -> Response)?
    private static var recorded: [URLRequest] = []
    private let deliveryLock = NSRecursiveLock()
    private var stopped = false

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recorded
    }

    static func prepare(_ handler: @escaping (URLRequest) throws -> Response) -> Void {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        recorded = []
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() -> Void {
        Self.lock.lock()
        Self.recorded.append(request)
        let handler = Self.handler
        Self.lock.unlock()
        do {
            guard let handler else { throw URLError(.unsupportedURL) }
            let response = try handler(request)
            if response.delay > 0 {
                DispatchQueue.global().asyncAfter(deadline: .now() + response.delay) { self.deliver(response) }
            } else {
                deliver(response)
            }
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    private func deliver(_ response: Response) -> Void {
        deliveryLock.lock()
        defer { deliveryLock.unlock() }
        guard !stopped, let http = HTTPURLResponse(url: request.url!, statusCode: response.status,
                                                 httpVersion: "HTTP/1.1", headerFields: nil) else { return }
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(response.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() -> Void {
        deliveryLock.lock()
        stopped = true
        deliveryLock.unlock()
    }
}
