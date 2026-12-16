import Foundation
import Reauth

/// One login attempt with the OAuth 2.0 authorization code grant and PKCE,
/// for a public client (RFC 7636, RFC 8252).
///
/// Most apps call ``authorize(_:prefersEphemeralSession:anchor:)``, which opens
/// the system browser sheet. To drive the browser yourself:
///
/// ```swift
/// let flow = PKCEFlow(configuration)
/// open(flow.authorizationURL)                       // in a browser, never a web view
/// let tokens = try await flow.tokens(fromCallback: redirectURL)
/// ```
///
/// Each attempt has its own verifier, `state` and `nonce`; never reuse one.
public struct PKCEFlow: Sendable {
    public struct Configuration: Sendable {
        public var authorizeURL: URL
        public var tokenURL: URL
        public var clientID: String
        /// A custom scheme (`com.example.app:/callback`) or, from iOS 17.4 and
        /// macOS 14.4, an `https` universal link.
        public var redirectURI: URL
        public var scopes: [String]
        /// Extra query items for the authorization URL, such as `prompt` or
        /// `login_hint`. They can't replace the ones this flow sets.
        public var additionalParameters: [String: String]
        public var session: URLSession
        public var clock: AuthClock

        public init(
            authorizeURL: URL,
            tokenURL: URL,
            clientID: String,
            redirectURI: URL,
            scopes: [String] = [],
            additionalParameters: [String: String] = [:],
            session: URLSession = .shared,
            clock: AuthClock = .system
        ) {
            self.authorizeURL = authorizeURL
            self.tokenURL = tokenURL
            self.clientID = clientID
            self.redirectURI = redirectURI
            self.scopes = scopes
            self.additionalParameters = additionalParameters
            self.session = session
            self.clock = clock
        }
    }

    public let configuration: Configuration
    public let pkce: PKCE
    /// Sent to the server and expected back unchanged in the redirect, so a
    /// redirect this app didn't start (CSRF) is rejected.
    public let state: String
    /// Sent when `scopes` contains `openid`. To use it, check that the ID
    /// token's `nonce` claim matches; this library doesn't validate ID tokens.
    public let nonce: String?

    public init(_ configuration: Configuration) {
        self.init(
            configuration, pkce: PKCE(), state: randomURLSafeString(byteCount: 16),
            nonce: configuration.scopes.contains("openid") ? randomURLSafeString(byteCount: 16) : nil
        )
    }

    init(_ configuration: Configuration, pkce: PKCE, state: String, nonce: String?) {
        self.configuration = configuration
        self.pkce = pkce
        self.state = state
        self.nonce = nonce
    }

    /// The URL to open in the browser. Query items already in
    /// `authorizeURL` are kept.
    public var authorizationURL: URL {
        var parameters = configuration.additionalParameters
        parameters["response_type"] = "code"
        parameters["client_id"] = configuration.clientID
        parameters["redirect_uri"] = configuration.redirectURI.absoluteString
        parameters["state"] = state
        parameters["code_challenge"] = pkce.challenge
        parameters["code_challenge_method"] = pkce.method
        parameters["scope"] = configuration.scopes.isEmpty ? nil : configuration.scopes.joined(separator: " ")
        parameters["nonce"] = nonce

        var components = URLComponents(url: configuration.authorizeURL, resolvingAgainstBaseURL: false)!
        components.percentEncodedQuery = [components.percentEncodedQuery, TokenEndpoint.formEncode(parameters)]
            .compactMap { $0 }.joined(separator: "&")
        return components.url!
    }

    /// The request that exchanges `code` for tokens.
    public func tokenRequest(code: String) -> URLRequest {
        TokenEndpoint.makeRequest(url: configuration.tokenURL, parameters: [
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": configuration.redirectURI.absoluteString,
            "client_id": configuration.clientID,
            "code_verifier": pkce.verifier,
        ])
    }

    /// Checks the redirect the browser landed on, then exchanges its code
    /// for tokens.
    ///
    /// - Throws: a ``PKCEError`` for a bad redirect (before any network
    ///   call), or ``Reauth/TokenEndpointError`` if the exchange fails.
    public func tokens(fromCallback callbackURL: URL) async throws -> Tokens {
        let code = try authorizationCode(from: callbackURL)
        let sentAt = configuration.clock.now()
        let (data, response) = try await configuration.session.data(for: tokenRequest(code: code))
        return try TokenEndpoint.decodeTokens(data, response, receivedAt: sentAt)
    }

    func authorizationCode(from callbackURL: URL) throws -> String {
        let redirect = configuration.redirectURI
        guard callbackURL.scheme?.lowercased() == redirect.scheme?.lowercased(),
              callbackURL.host?.lowercased() == redirect.host?.lowercased(),
              callbackURL.path == redirect.path
        else { throw PKCEError.unexpectedRedirect }

        let items = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in items.first { $0.name == name }?.value }
        // Check `state` first: an error redirect could be forged too.
        guard value("state") == state else { throw PKCEError.stateMismatch }
        if let error = value("error") {
            throw PKCEError.authorizationFailed(code: error, description: value("error_description"))
        }
        guard let code = value("code"), !code.isEmpty else { throw PKCEError.missingCode }
        return code
    }
}

public enum PKCEError: Error, Equatable, Sendable {
    /// The user closed the browser sheet, or the calling task was cancelled.
    case cancelled
    /// The browser sheet couldn't be shown, or the redirect URI isn't
    /// supported on this OS version.
    case couldNotStart
    /// The redirect doesn't match ``PKCEFlow/Configuration/redirectURI``.
    case unexpectedRedirect
    /// The redirect's `state` isn't the one this attempt sent.
    case stateMismatch
    /// The server redirected with an OAuth error, such as `access_denied`.
    case authorizationFailed(code: String, description: String?)
    /// The redirect has no authorization code.
    case missingCode
}

extension PKCEFlow {
    /// The whole flow with a pluggable browser step: `openBrowser` opens the
    /// URL and returns the redirect URL it lands on. Used by the
    /// `ASWebAuthenticationSession` wrapper, and by tests. Runs on the
    /// caller's actor, so a main-actor `openBrowser` can be passed in.
    static func authorize(
        _ configuration: Configuration,
        isolation: isolated (any Actor)? = #isolation,
        openBrowser: (URL) async throws -> URL
    ) async throws -> Tokens {
        let flow = PKCEFlow(configuration)
        let callbackURL = try await openBrowser(flow.authorizationURL)
        return try await flow.tokens(fromCallback: callbackURL)
    }
}
