import Foundation
import Testing
@testable import Reauth

@Suite(.timeLimit(.minutes(1)))
struct OAuth2Tests {
    let server = StubServer { _ in .status(200, #"{"access_token":"new-access","token_type":"Bearer","expires_in":3600,"refresh_token":"new-refresh"}"#) }
    let clock = ManualClock()
    var tokenURL: URL { server.url(server.apiHost, "/oauth/token") }

    func refresher(scopes: [String] = [], additionalParameters: [String: String] = [:]) -> Refresher {
        .oauth2(tokenURL: tokenURL, clientID: "ios-app", scopes: scopes, additionalParameters: additionalParameters,
                session: server.session, clock: clock.authClock)
    }

    func respond(_ status: Int, _ body: String) {
        server.respond { _ in .status(status, body) }
    }

    // MARK: Request

    @Test func sendsARefreshTokenGrant() async throws {
        _ = try await refresher().refresh("old-refresh")

        let request = try #require(server.requests.first)
        #expect(request.url == tokenURL)
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.formFields == ["grant_type": "refresh_token", "refresh_token": "old-refresh", "client_id": "ios-app"])
    }

    @Test func sendsScopesAndExtraParametersWithoutOverridingTheGrant() async throws {
        _ = try await refresher(
            scopes: ["read", "write"],
            additionalParameters: ["resource": "https://api.example.com", "grant_type": "password"]
        ).refresh("rt")

        #expect(server.requests[0].formFields == [
            "grant_type": "refresh_token", "refresh_token": "rt", "client_id": "ios-app",
            "scope": "read write", "resource": "https://api.example.com",
        ])
    }

    @Test func formEncodingEscapesEverythingButUnreservedCharacters() {
        let body = TokenEndpoint.formEncode(["b": "a+b c/=&é", "a": "A-z_0.9~"])
        #expect(String(decoding: body, as: UTF8.self) == "a=A-z_0.9~&b=a%2Bb%20c%2F%3D%26%C3%A9")
    }

    // MARK: Response

    @Test func decodesTheTokenResponse() async throws {
        let sentAt = clock.now
        let tokens = try await refresher().refresh("rt")

        #expect(tokens == Tokens(accessToken: "new-access", refreshToken: "new-refresh", expiresAt: sentAt.addingTimeInterval(3600)))
    }

    @Test func missingRefreshTokenIsNil() async throws {
        respond(200, #"{"access_token":"a","token_type":"Bearer","expires_in":60}"#)
        #expect(try await refresher().refresh("rt").refreshToken == nil)
    }

    @Test func expiresInAsAStringIsAccepted() async throws {
        respond(200, #"{"access_token":"a","expires_in":"120"}"#)
        #expect(try await refresher().refresh("rt").expiresAt == clock.now.addingTimeInterval(120))
    }

    @Test func missingExpiresInFallsBackToTheJWT() async throws {
        let jwt = makeJWT(payload: #"{"exp":2000000}"#)
        respond(200, #"{"access_token":"\#(jwt)"}"#)
        #expect(try await refresher().refresh("rt").expiresAt == Date(timeIntervalSince1970: 2_000_000))
    }

    @Test func malformedSuccessIsATransientError() async throws {
        respond(200, "<html>proxy login</html>")
        let error = await #expect(throws: DecodingError.self) { try await refresher().refresh("rt") }
        #expect(FailureClassifier.default.classify(try #require(error)) == .transient)
    }

    // MARK: Errors

    @Test(arguments: [
        (400, #"{"error":"invalid_grant","error_description":"Token revoked"}"#,
         TokenEndpointError(statusCode: 400, code: "invalid_grant", message: "Token revoked"), RefreshFailureKind.terminal),
        (401, #"{"error":"invalid_client"}"#, TokenEndpointError(statusCode: 401, code: "invalid_client"), .terminal),
        (503, "Service Unavailable", TokenEndpointError(statusCode: 503), .transient),
        (429, #"{"error":"slow_down"}"#, TokenEndpointError(statusCode: 429, code: "slow_down"), .transient),
    ])
    func errorResponsesBecomeTokenEndpointErrors(status: Int, body: String, expected: TokenEndpointError, kind: RefreshFailureKind) async throws {
        respond(status, body)
        let error = await #expect(throws: TokenEndpointError.self) { try await refresher().refresh("rt") }
        #expect(error == expected)
        #expect(FailureClassifier.default.classify(try #require(error)) == kind)
    }

    // MARK: End to end

    @Test func a401IsFixedThroughTheTokenEndpoint() async throws {
        let api = server.url(server.apiHost, "/me")
        server.respond { request in
            if request.url == tokenURL {
                return .status(200, #"{"access_token":"fresh","expires_in":3600,"refresh_token":"rt-2"}"#)
            }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer fresh" ? .status(200, "me") : .status(401)
        }
        let store: any TokenStore = InMemoryTokenStore()
        let auth = AuthCoordinator(store: store, refresher: refresher(), configuration: .init(clock: clock.authClock))
        await auth.login(Tokens(accessToken: "stale", refreshToken: "rt-1", expiresAt: nil))
        let session = AuthenticatedSession(coordinator: auth, authorizedHosts: [server.apiHost], session: server.session)

        let (data, _) = try await session.data(for: URLRequest(url: api))

        #expect(String(decoding: data, as: UTF8.self) == "me")
        #expect(server.requests.map(\.url?.path) == ["/me", "/oauth/token", "/me"])
        #expect(server.requests[1].formFields["refresh_token"] == "rt-1")
        #expect(try await store.load()?.refreshToken == "rt-2")
    }

    @Test func revokedRefreshTokenLogsTheUserOut() async throws {
        server.respond { request in
            request.url == tokenURL ? .status(400, #"{"error":"invalid_grant"}"#) : .status(401)
        }
        let auth = AuthCoordinator(store: InMemoryTokenStore(), refresher: refresher(), configuration: .init(clock: clock.authClock))
        await auth.login(Tokens(accessToken: "stale", refreshToken: "rt-1", expiresAt: nil))
        let session = AuthenticatedSession(coordinator: auth, authorizedHosts: [server.apiHost], session: server.session)

        await #expect(throws: AuthError.sessionExpired) {
            try await session.data(for: URLRequest(url: server.url(server.apiHost, "/me")))
        }
        await #expect(throws: AuthError.notAuthenticated) { try await auth.validToken() }
    }
}
