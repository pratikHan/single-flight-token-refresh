import Foundation
import Reauth
import ReauthTestSupport
import Testing
@testable import ReauthPKCE

@Suite(.timeLimit(.minutes(1)))
struct PKCEFlowTests {
    let server = StubServer { _ in .status(200, #"{"access_token":"access","expires_in":3600,"refresh_token":"refresh"}"#) }
    let redirect = URL(string: "com.example.app:/oauth/callback")!

    func configuration(scopes: [String] = ["profile", "offline_access"], extra: [String: String] = [:]) -> PKCEFlow.Configuration {
        .init(
            authorizeURL: server.url(server.otherHost, "/authorize"),
            tokenURL: server.url(server.otherHost, "/token"),
            clientID: "ios-app", redirectURI: redirect, scopes: scopes,
            additionalParameters: extra, session: server.session
        )
    }

    /// A flow with fixed values, so URLs can be compared exactly.
    func flow(scopes: [String] = ["profile", "offline_access"], extra: [String: String] = [:]) -> PKCEFlow {
        PKCEFlow(
            configuration(scopes: scopes, extra: extra),
            pkce: PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")!, state: "the-state", nonce: nil
        )
    }

    func queryItems(_ url: URL) -> [String: String] {
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func callback(_ query: String) -> URL { URL(string: "com.example.app:/oauth/callback?\(query)")! }

    // MARK: Authorization URL

    @Test func authorizationURLHasEveryPKCEParameter() {
        let url = flow().authorizationURL

        #expect(url.host == server.otherHost && url.path == "/authorize")
        #expect(queryItems(url) == [
            "response_type": "code",
            "client_id": "ios-app",
            "redirect_uri": "com.example.app:/oauth/callback",
            "scope": "profile offline_access",
            "state": "the-state",
            "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
            "code_challenge_method": "S256",
        ])
        #expect(url.absoluteString.contains("scope=profile%20offline_access"))
        #expect(url.absoluteString.contains("redirect_uri=com.example.app%3A%2Foauth%2Fcallback"))
    }

    @Test func extraParametersAreAddedButCannotReplaceOurs() {
        let url = flow(extra: ["prompt": "login", "state": "attacker", "code_challenge_method": "plain"]).authorizationURL

        #expect(queryItems(url)["prompt"] == "login")
        #expect(queryItems(url)["state"] == "the-state")
        #expect(queryItems(url)["code_challenge_method"] == "S256")
    }

    @Test func existingQueryItemsAreKept() {
        var configuration = configuration()
        configuration.authorizeURL = URL(string: "https://login.example.com/authorize?p=b2c_signin")!
        let items = queryItems(PKCEFlow(configuration).authorizationURL)

        #expect(items["p"] == "b2c_signin")
        #expect(items["response_type"] == "code")
    }

    @Test func eachAttemptHasItsOwnSecrets() {
        let a = PKCEFlow(configuration()), b = PKCEFlow(configuration())
        #expect(a.pkce != b.pkce)
        #expect(a.state != b.state)
        #expect(a.state.count >= 22)  // 16 random bytes
    }

    @Test func nonceIsSentOnlyForOpenIDConnect() throws {
        let oidc = PKCEFlow(configuration(scopes: ["openid", "profile"]))
        let nonce = try #require(oidc.nonce)
        #expect(queryItems(oidc.authorizationURL)["nonce"] == nonce)

        let plain = PKCEFlow(configuration(scopes: ["profile"]))
        #expect(plain.nonce == nil)
        #expect(queryItems(plain.authorizationURL)["nonce"] == nil)
    }

    // MARK: Callback validation (no network call on failure)

    @Test(arguments: [
        ("code=abc&state=forged", PKCEError.stateMismatch),
        ("code=abc", .stateMismatch),
        ("error=access_denied&error_description=No&state=forged", .stateMismatch),
        ("error=access_denied&error_description=User%20said%20no&state=the-state",
         .authorizationFailed(code: "access_denied", description: "User said no")),
        ("state=the-state", .missingCode),
        ("code=&state=the-state", .missingCode),
    ])
    func badCallbacksAreRejected(query: String, expected: PKCEError) async {
        await #expect(throws: expected) { try await flow().tokens(fromCallback: callback(query)) }
        #expect(server.requests.isEmpty)
    }

    @Test(arguments: [
        "com.example.other:/oauth/callback?code=abc&state=the-state",
        "com.example.app:/elsewhere?code=abc&state=the-state",
        "https://evil.example/oauth/callback?code=abc&state=the-state",
    ])
    func callbackToAnotherURIIsRejected(url: String) async {
        await #expect(throws: PKCEError.unexpectedRedirect) { try await flow().tokens(fromCallback: URL(string: url)!) }
        #expect(server.requests.isEmpty)
    }

    // MARK: Code exchange

    @Test func tokenRequestSendsTheVerifier() {
        let request = flow().tokenRequest(code: "the code")

        #expect(request.url == server.url(server.otherHost, "/token"))
        #expect(request.httpMethod == "POST")
        #expect(request.formFields == [
            "grant_type": "authorization_code",
            "code": "the code",
            "redirect_uri": "com.example.app:/oauth/callback",
            "client_id": "ios-app",
            "code_verifier": "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk",
        ])
    }

    @Test func validCallbackIsExchangedForTokens() async throws {
        let tokens = try await flow().tokens(fromCallback: callback("code=abc&state=the-state"))

        #expect(tokens.accessToken == "access")
        #expect(tokens.refreshToken == "refresh")
        #expect(server.requests.count == 1)
        #expect(server.requests[0].formFields["code"] == "abc")
        #expect(server.requests[0].formFields["code_verifier"] == "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
    }

    @Test func exchangeErrorsAreTokenEndpointErrors() async {
        server.respond { _ in .status(400, #"{"error":"invalid_grant","error_description":"Code expired"}"#) }

        await #expect(throws: TokenEndpointError(statusCode: 400, code: "invalid_grant", message: "Code expired")) {
            try await flow().tokens(fromCallback: callback("code=abc&state=the-state"))
        }
    }

    // MARK: Whole flow with a fake browser

    @Test func authorizeRunsTheWholeFlow() async throws {
        var challenge = ""
        let tokens = try await PKCEFlow.authorize(configuration()) { url in
            // The fake browser: the server redirects back with the state it was given.
            challenge = queryItems(url)["code_challenge"]!
            return callback("code=xyz&state=\(queryItems(url)["state"]!)")
        }

        #expect(tokens.accessToken == "access")
        let fields = server.requests[0].formFields
        #expect(fields["code"] == "xyz")
        // The verifier sent to the token endpoint is the one behind the challenge.
        #expect(PKCE(verifier: fields["code_verifier"] ?? "")?.challenge == challenge)
    }

    @Test func browserCancellationStopsTheFlow() async {
        await #expect(throws: PKCEError.cancelled) {
            try await PKCEFlow.authorize(configuration()) { _ in throw PKCEError.cancelled }
        }
        #expect(server.requests.isEmpty)
    }
}
