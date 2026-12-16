import Foundation
import Testing
@testable import Reauth
import ReauthTestSupport

@Suite(.timeLimit(.minutes(1)))
struct AuthenticatedSessionTests {
    /// Accepts any token except `access-stale`.
    let server = StubServer { request in
        request.value(forHTTPHeaderField: "Authorization") == "Bearer access-stale" ? .status(401) : .status(200, "ok")
    }
    let spy = RefreshSpy()

    /// A session logged in with `token`, which has no expiry, so it is only
    /// replaced after the server rejects it.
    func makeAPI(token: String = "access-stale", unauthorized: UnauthorizedRule = .status401) async -> AuthenticatedSession {
        let auth = AuthCoordinator(store: InMemoryTokenStore(), refresher: spy.refresher)
        await auth.login(Tokens(accessToken: token, refreshToken: "refresh-0", expiresAt: nil))
        return AuthenticatedSession(coordinator: auth, authorizedHosts: [server.apiHost], session: server.session, unauthorized: unauthorized)
    }

    func get(_ api: AuthenticatedSession, _ url: URL? = nil, authorized: Bool = true) async throws -> (String, Int) {
        let (data, response) = try await api.data(for: URLRequest(url: url ?? server.url(server.apiHost)), authorized: authorized)
        return (String(decoding: data, as: UTF8.self), (response as! HTTPURLResponse).statusCode)
    }

    // MARK: Header injection

    @Test func addsTheBearerToken() async throws {
        let api = await makeAPI(token: "access-good")

        #expect(try await get(api) == ("ok", 200))
        #expect(server.authorizations == ["Bearer access-good"])
        #expect(await spy.callCount == 0)
    }

    @Test func headerNameAndFormatAreConfigurable() async throws {
        let auth = AuthCoordinator(store: InMemoryTokenStore(), refresher: spy.refresher)
        await auth.login(Tokens(accessToken: "abc", refreshToken: nil, expiresAt: nil))
        let api = AuthenticatedSession(
            coordinator: auth, authorizedHosts: [server.apiHost], session: server.session,
            headerName: "X-Api-Token", headerValue: { "Token \($0)" }
        )

        _ = try await get(api)
        #expect(server.requests[0].value(forHTTPHeaderField: "X-Api-Token") == "Token abc")
        #expect(server.authorizations == [nil])
    }

    // MARK: Host allowlist and opt-out

    @Test func otherHostsNeverGetTheToken() async throws {
        let api = await makeAPI(token: "access-good")

        _ = try await get(api, server.url(server.otherHost))
        #expect(server.authorizations == [nil])
    }

    @Test func plainHTTPNeverGetsTheToken() async throws {
        let api = await makeAPI(token: "access-good")

        _ = try await get(api, server.url(server.apiHost, scheme: "http"))
        #expect(server.authorizations == [nil])
    }

    @Test func hostMatchIgnoresCase() async throws {
        let api = await makeAPI(token: "access-good")
        let upperCaseAllowlist = AuthenticatedSession(
            coordinator: api.coordinator, authorizedHosts: [server.apiHost.uppercased()], session: server.session
        )

        _ = try await get(api, server.url(server.apiHost.uppercased()))
        _ = try await get(upperCaseAllowlist)
        #expect(server.authorizations == ["Bearer access-good", "Bearer access-good"])
    }

    @Test func optedOutRequestsSkipTheCoordinator() async throws {
        // Logged out: asking the coordinator for a token would throw.
        let auth = AuthCoordinator(store: InMemoryTokenStore(), refresher: spy.refresher)
        let api = AuthenticatedSession(coordinator: auth, authorizedHosts: [server.apiHost], session: server.session)

        #expect(try await get(api, authorized: false) == ("ok", 200))
        #expect(server.authorizations == [nil])
        await #expect(throws: AuthError.notAuthenticated) { try await get(api) }
    }

    @Test func redirectToAnotherHostDropsTheToken() async throws {
        let api = await makeAPI(token: "access-good")
        let target = server.url(server.otherHost, "/landing")
        server.respond { $0.url?.host == server.apiHost ? .redirect(to: target) : .status(200, "ok") }

        #expect(try await get(api) == ("ok", 200))
        #expect(server.requests.map(\.url?.host) == [server.apiHost, server.otherHost])
        #expect(server.authorizations == ["Bearer access-good", nil])
    }

    @Test func redirectWithinTheAllowlistKeepsTheToken() async throws {
        let api = await makeAPI(token: "access-good")
        let target = server.url(server.apiHost, "/v2")
        server.respond { $0.url?.path == "/v2" ? .status(200, "ok") : .redirect(to: target) }

        #expect(try await get(api) == ("ok", 200))
        #expect(server.authorizations == ["Bearer access-good", "Bearer access-good"])
    }

    // MARK: 401 → refresh → retry once

    @Test func rejectedTokenIsRefreshedAndTheRequestRetried() async throws {
        let api = await makeAPI()

        #expect(try await get(api) == ("ok", 200))
        #expect(server.authorizations == ["Bearer access-stale", "Bearer access-1"])
        #expect(await spy.receivedRefreshTokens == ["refresh-0"])
    }

    @Test func secondRejectionThrowsUnauthorizedWithoutAnotherRefresh() async throws {
        let api = await makeAPI()
        server.respond { _ in .status(401) }

        await #expect(throws: AuthError.unauthorized) { try await get(api) }
        #expect(server.requests.count == 2)
        #expect(await spy.callCount == 1)
    }

    @Test func rejectionOfAnUnauthorizedRequestIsReturnedAsIs() async throws {
        let api = await makeAPI()
        server.respond { _ in .status(401) }

        #expect(try await get(api, server.url(server.otherHost)).1 == 401)
        #expect(try await get(api, authorized: false).1 == 401)
        #expect(await spy.callCount == 0)
    }

    @Test func refreshFailureReachesTheCaller() async throws {
        let api = await makeAPI()
        await spy.fail(with: TokenEndpointError(statusCode: 400, code: "invalid_grant"))

        await #expect(throws: AuthError.sessionExpired) { try await get(api) }
        #expect(server.requests.count == 1)
    }

    @Test func concurrent401sShareOneRefresh() async throws {
        let api = await makeAPI()

        let statuses = try await withThrowingTaskGroup(of: Int.self) { group in
            for _ in 0..<50 { group.addTask { try await get(api).1 } }
            return try await group.reduce(into: []) { $0.append($1) }
        }

        #expect(statuses == Array(repeating: 200, count: 50))
        #expect(await spy.callCount == 1)
        #expect(server.authorizations.filter { $0 == "Bearer access-1" }.count == 50)
    }

    @Test func uploadIsRetriedWithTheSameBody() async throws {
        let api = await makeAPI()
        let request = URLRequest(url: server.url(server.apiHost))

        let (data, _) = try await api.upload(for: { var r = request; r.httpMethod = "POST"; return r }(), from: Data("hello".utf8))
        #expect(String(decoding: data, as: UTF8.self) == "ok")
        #expect(server.requests.map(\.httpMethod) == ["POST", "POST"])
        #expect(server.authorizations == ["Bearer access-stale", "Bearer access-1"])
    }

    @Test func downloadIsRetriedAndTheRejectedFileDeleted() async throws {
        let api = await makeAPI()
        let rejectedBody = "rejected-\(server.id)"
        server.respond { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer access-stale" ? .status(401, rejectedBody) : .status(200, "file")
        }

        let (url, response) = try await api.download(for: URLRequest(url: server.url(server.apiHost)))
        defer { try? FileManager.default.removeItem(at: url) }
        #expect((response as! HTTPURLResponse).statusCode == 200)
        #expect(try String(contentsOf: url, encoding: .utf8) == "file")
        #expect(server.requests.count == 2)
        #expect(try downloadedFiles(containing: rejectedBody).isEmpty)
    }

    /// Files `URLSession` downloaded into the temporary directory with this content.
    func downloadedFiles(containing text: String) throws -> [URL] {
        let directory = FileManager.default.temporaryDirectory
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("CFNetworkDownload_") }
            .filter { (try? String(contentsOf: $0, encoding: .utf8)) == text }
    }

    // MARK: Unauthorized rules

    @Test func invalidTokenChallengeTriggersARefresh() async throws {
        let api = await makeAPI(unauthorized: .invalidTokenChallenge)
        server.respond { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer access-stale"
                ? .status(403, headers: ["WWW-Authenticate": #"Bearer error="invalid_token""#])
                : .status(200, "ok")
        }

        #expect(try await get(api) == ("ok", 200))
        #expect(await spy.callCount == 1)
    }

    @Test func customRuleCanReadTheBody() async throws {
        let api = await makeAPI(unauthorized: UnauthorizedRule { _, body in
            body.map { String(decoding: $0, as: UTF8.self).contains("token_expired") } ?? false
        })
        server.respond { request in
            request.value(forHTTPHeaderField: "Authorization") == "Bearer access-stale"
                ? .status(200, #"{"error":"token_expired"}"#)
                : .status(200, "ok")
        }

        #expect(try await get(api) == ("ok", 200))
        #expect(await spy.callCount == 1)
    }

    @Test(arguments: [
        (401, [String: String](), true),
        (403, [:], false),
        (401, ["WWW-Authenticate": #"Bearer error="invalid_token""#], true),
    ])
    func defaultRuleMatchesOnly401(status: Int, headers: [String: String], expected: Bool) {
        let response = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: status, httpVersion: nil, headerFields: headers)!
        #expect(UnauthorizedRule.status401.matches(response, nil) == expected)
    }

    @Test(arguments: [
        (#"Bearer error="invalid_token""#, true),
        (#"bearer realm="x", error="invalid_token", error_description="expired""#, true),
        (#"Bearer error="insufficient_scope""#, false),
        (#"Basic realm="invalid_token""#, false),
    ])
    func invalidTokenChallengeParsesTheHeader(header: String, expected: Bool) {
        let response = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 401, httpVersion: nil, headerFields: ["WWW-Authenticate": header])!
        #expect(UnauthorizedRule.invalidTokenChallenge.matches(response, nil) == expected)
    }
}
