import Foundation
import XCTest
@testable import Douvo

final class ASRSessionRenewalTests: XCTestCase {
    // MARK: - Doubao Web Params & Keepalive

    func testDoubaoParamsProactiveRenewalWindow() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let farExpiry = now.addingTimeInterval(7 * 24 * 3600)
        let soonExpiry = now.addingTimeInterval(12 * 3600)

        let fresh = DoubaoASRParams(
            httpCookies: [try makeCookie(name: "sessionid", domain: ".doubao.com", value: "v1", expires: farExpiry)],
            deviceId: "dev",
            webId: "web"
        )
        XCTAssertFalse(fresh.needsProactiveRenewal(at: now, leadTime: 48 * 3600))

        let expiringSoon = DoubaoASRParams(
            httpCookies: [try makeCookie(name: "sessionid", domain: ".doubao.com", value: "v1", expires: soonExpiry)],
            deviceId: "dev",
            webId: "web"
        )
        XCTAssertTrue(expiringSoon.needsProactiveRenewal(at: now, leadTime: 48 * 3600))
    }

    func testDoubaoParamsMergesSetCookiesUpdatesExpiryAndIgnoresForeignDomains() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let oldExpiry = now.addingTimeInterval(3600)
        let newExpiry = now.addingTimeInterval(30 * 24 * 3600)

        let initial = DoubaoASRParams(
            httpCookies: [
                try makeCookie(name: "sessionid", domain: ".doubao.com", value: "old-session", expires: oldExpiry),
                try makeCookie(name: "ttwid", domain: ".doubao.com", value: "old-ttwid", expires: oldExpiry)
            ],
            deviceId: "dev-1",
            webId: "web-1"
        )

        let incoming = [
            try makeCookie(name: "sessionid", domain: ".doubao.com", value: "new-session", expires: newExpiry),
            try makeCookie(name: "ttwid", domain: ".doubao.com", value: "", expires: now.addingTimeInterval(-10)),
            try makeCookie(name: "sessionid", domain: ".example.com", value: "foreign", expires: newExpiry)
        ]

        let (merged, didChange) = initial.merging(httpCookies: incoming, at: now)
        XCTAssertTrue(didChange)
        XCTAssertEqual(merged.cookies["sessionid"], "new-session")
        XCTAssertEqual(merged.cookieExpiresAt["sessionid"], newExpiry)
        XCTAssertNil(merged.cookies["ttwid"])
        XCTAssertNil(merged.cookieExpiresAt["ttwid"])
        XCTAssertEqual(merged.deviceId, "dev-1")
        XCTAssertEqual(merged.webId, "web-1")
        XCTAssertNotEqual(merged.authCookieSignature(), initial.authCookieSignature())
    }

    func testDoubaoKeepaliveExtractsSetCookiesOnValidResponse() async throws {
        let session = makeMockSession { request in
            XCTAssertEqual(request.url, DoubaoWebSessionKeepalive.keepaliveURL)
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Origin"), "https://www.doubao.com")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/json",
                    "Set-Cookie": "sessionid=renewed-sid; Domain=.doubao.com; Path=/; Max-Age=2592000"
                ]
            )!
            return (response, Data(#"{"code":0,"data":{}}"#.utf8))
        }

        let params = DoubaoASRParams(
            cookies: ["sessionid": "old-sid"],
            deviceId: "dev-1",
            webId: "web-1"
        )
        let result = await DoubaoWebSessionKeepalive.probe(params: params, urlSession: session)
        guard case let .valid(cookies) = result else {
            return XCTFail("Expected valid probe result, got \(result)")
        }
        XCTAssertEqual(cookies.first(where: { $0.name == "sessionid" })?.value, "renewed-sid")
    }

    func testDoubaoKeepaliveDetectsAuthExpiryAndTreatsServerErrorAsInconclusive() async {
        let expiredSession = makeMockSession { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json"]
            )!
            return (response, Data(#"{"code":710012001,"msg":"login expired"}"#.utf8))
        }
        let params = DoubaoASRParams(cookies: ["sessionid": "sid"], deviceId: "d", webId: "w")
        let expiredResult = await DoubaoWebSessionKeepalive.probe(params: params, urlSession: expiredSession)
        XCTAssertEqual(expiredResult, .authExpired(code: 710012001))

        let http401Session = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let http401Result = await DoubaoWebSessionKeepalive.probe(params: params, urlSession: http401Session)
        XCTAssertEqual(http401Result, .authExpired(code: 401))

        let serverErrorSession = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
            return (response, Data())
        }
        let serverErrorResult = await DoubaoWebSessionKeepalive.probe(params: params, urlSession: serverErrorSession)
        XCTAssertEqual(serverErrorResult, .inconclusive)
    }

    // MARK: - Bage Shuo Params & Rehydration

    func testBageshuoParamsMergesYoudaoCookiesAndExposesRehydrationToken() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let initial = BageshuoASRParams(
            cookies: ["DICT-PC": "pc-token", "DICT_UT": "user-1"],
            cookieExpiresAt: ["DICT_UT": now.addingTimeInterval(1800)],
            typelessUser: "user-1",
            deviceID: "dev-bage"
        )
        XCTAssertEqual(initial.rehydrationToken, "pc-token")
        XCTAssertTrue(initial.needsProactiveRenewal(at: now, leadTime: 24 * 3600))

        let renewedExpiry = now.addingTimeInterval(14 * 24 * 3600)
        let incoming = [
            try makeCookie(name: "DICT_UT", domain: ".youdao.com", value: "user-1-fresh", expires: renewedExpiry),
            try makeCookie(name: "ignored", domain: ".other.com", value: "nope", expires: renewedExpiry)
        ]
        let (merged, didChange) = initial.merging(httpCookies: incoming, at: now)
        XCTAssertTrue(didChange)
        XCTAssertEqual(merged.cookies["DICT_UT"], "user-1-fresh")
        XCTAssertEqual(merged.cookies["DICT-PC"], "pc-token")
        XCTAssertNil(merged.cookies["ignored"])
        XCTAssertEqual(merged.deviceID, "dev-bage")
        XCTAssertFalse(merged.needsProactiveRenewal(at: now, leadTime: 24 * 3600))
    }

    func testBageshuoWebViewSessionRehydratesViaAccountPollWithDictPC() async {
        let session = makeMockSession { request in
            XCTAssertEqual(request.url?.absoluteString, "https://dict.youdao.com/login/acc/poll")
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Typeless-User"), "user-42")
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Content-Type": "application/json",
                    "Set-Cookie": "DICT_UT=refreshed-ut; Domain=.youdao.com; Path=/; Max-Age=86400"
                ]
            )!
            return (response, Data(#"{"login":true}"#.utf8))
        }

        let existing = BageshuoASRParams(
            cookies: ["DICT-PC": "stored-pc-token", "DICT_UT": "old-ut"],
            typelessUser: "user-42",
            deviceID: "dev-42"
        )
        let refreshed = await BageshuoInstalledAppCredentialImporter.rehydrate(
            accountSessionToken: "stored-pc-token",
            typelessUser: "user-42",
            deviceID: "dev-42",
            existingParams: existing,
            urlSession: session
        )
        XCTAssertEqual(refreshed?.cookies["DICT_UT"], "refreshed-ut")
        XCTAssertEqual(refreshed?.cookies["DICT-PC"], "stored-pc-token")
        XCTAssertEqual(refreshed?.typelessUser, "user-42")
        XCTAssertEqual(refreshed?.deviceID, "dev-42")
    }

    func testBageshuoSessionKeepaliveDetectsLoginFalseAndExtractsSetCookie() async {
        let validSession = makeMockSession { request in
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 200,
                httpVersion: nil,
                headerFields: [
                    "Set-Cookie": "DICT_UT=fresh-ut; Domain=.youdao.com; Path=/"
                ]
            )!
            return (response, Data(#"{"login":true}"#.utf8))
        }
        let params = BageshuoASRParams(cookies: ["DICT_UT": "old-ut"], typelessUser: "u1")
        let validResult = await BageshuoSessionKeepalive.probe(params: params, urlSession: validSession)
        guard case let .valid(cookies) = validResult else {
            return XCTFail("Expected valid Bage Shuo probe result, got \(validResult)")
        }
        XCTAssertEqual(cookies.first(where: { $0.name == "DICT_UT" })?.value, "fresh-ut")

        let expiredSession = makeMockSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (response, Data(#"{"login":false}"#.utf8))
        }
        let expiredResult = await BageshuoSessionKeepalive.probe(params: params, urlSession: expiredSession)
        XCTAssertEqual(expiredResult, .authExpired(code: 401))
    }

    // MARK: - Chatterfly Token Renewal

    func testChatterflyTokenProactiveRenewalWindowAndMerge() {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let original = ChatterflyAuthToken(
            accessToken: "old-access",
            refreshToken: "keep-refresh",
            tokenType: "Bearer",
            userID: "uid-1",
            expiresAt: now.addingTimeInterval(300)
        )
        XCTAssertTrue(original.needsProactiveRenewal(at: now, leadTime: 600))
        XCTAssertFalse(original.needsProactiveRenewal(at: now, leadTime: 60))

        let refreshed = ChatterflyAuthToken(
            accessToken: "new-access",
            refreshToken: nil,
            tokenType: nil,
            userID: nil,
            expiresAt: now.addingTimeInterval(7200)
        )
        let merged = original.mergedWithRefreshed(refreshed)
        XCTAssertEqual(merged.accessToken, "new-access")
        XCTAssertEqual(merged.refreshToken, "keep-refresh")
        XCTAssertEqual(merged.tokenType, "Bearer")
        XCTAssertEqual(merged.userID, "uid-1")
        XCTAssertEqual(merged.expiresAt, now.addingTimeInterval(7200))
    }

    func testChatterflyParseRefreshTokenResponsePreservesFallbackAndRejectsErrors() throws {
        let successData = Data(#"{"code":0,"data":{"access_token":"fresh-access","expires_in":3600}}"#.utf8)
        let parsed = try ChatterflyEncryptWallClient.parseRefreshTokenResponse(
            successData,
            fallbackRefreshToken: "fallback-refresh",
            existingUserID: "user-9"
        )
        XCTAssertEqual(parsed.accessToken, "fresh-access")
        XCTAssertEqual(parsed.refreshToken, "fallback-refresh")
        XCTAssertEqual(parsed.userID, "user-9")
        XCTAssertTrue(parsed.isUsable)

        let rejectedData = Data(#"{"code":401,"msg":"refresh token expired"}"#.utf8)
        XCTAssertThrowsError(
            try ChatterflyEncryptWallClient.parseRefreshTokenResponse(
                rejectedData,
                fallbackRefreshToken: "fallback-refresh",
                existingUserID: "user-9"
            )
        )
    }

    func testChatterflyASRClientInvokesLazyRefresherWhenInitialTokenMissing() {
        let refresherCalled = expectation(description: "Chatterfly lazy refresher invoked")
        let authErrorCalled = expectation(description: "Chatterfly auth error emitted after failed refresh")

        let client = ChatterflyASRClient(
            tokenProvider: { nil },
            tokenRefresher: { rejectedToken in
                XCTAssertNil(rejectedToken)
                refresherCalled.fulfill()
                return nil
            }
        )
        client.onAuthError = { _ in
            authErrorCalled.fulfill()
        }

        client.connect()
        wait(for: [refresherCalled, authErrorCalled], timeout: 3)
        client.disconnect()
    }

    // MARK: - Helpers

    private func makeCookie(
        name: String,
        domain: String,
        path: String = "/",
        value: String,
        expires: Date? = nil
    ) throws -> HTTPCookie {
        var properties: [HTTPCookiePropertyKey: Any] = [
            .domain: domain,
            .path: path,
            .name: name,
            .value: value
        ]
        if let expires {
            properties[.expires] = expires
        }
        return try XCTUnwrap(HTTPCookie(properties: properties))
    }

    private func makeMockSession(
        handler: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)
    ) -> URLSession {
        let key = UUID().uuidString
        RenewalMockURLProtocol.register(key: key, handler: handler)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [RenewalMockURLProtocol.self]
        configuration.httpAdditionalHeaders = [RenewalMockURLProtocol.handlerKeyHeader: key]
        return URLSession(configuration: configuration)
    }
}

private final class RenewalMockURLProtocol: URLProtocol {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var handlers: [String: Handler] = [:]
    }

    static let handlerKeyHeader = "X-Douvo-Renewal-Test-Key"
    private static let storage = Storage()

    static func register(
        key: String,
        handler: @escaping Handler
    ) {
        storage.lock.lock()
        storage.handlers[key] = handler
        storage.lock.unlock()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let key = request.value(forHTTPHeaderField: Self.handlerKeyHeader) ?? ""
        Self.storage.lock.lock()
        let handler = Self.storage.handlers[key]
        Self.storage.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
