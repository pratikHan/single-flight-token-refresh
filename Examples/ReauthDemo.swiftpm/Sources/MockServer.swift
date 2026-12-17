import Foundation

/// A fake OAuth server and API that run inside the app, so the demo needs no
/// backend. Requests reach it through ``MockURLProtocol``.
///
/// It behaves like a strict real server: only the newest access token is
/// accepted, access tokens expire, and refresh tokens rotate (reusing one
/// fails with `invalid_grant`). Responses are delayed, so concurrent
/// requests really do overlap with the refresh.
final class MockServer: @unchecked Sendable {
    static let shared = MockServer()

    static let apiHost = "api.reauth-demo.example"
    static let authHost = "auth.reauth-demo.example"
    static let tokenURL = URL(string: "https://\(authHost)/oauth/token")!
    static let profileURL = URL(string: "https://\(apiHost)/me")!

    struct Stats: Sendable, Equatable {
        var tokenCalls = 0
        var accepted = 0
        var rejected = 0
    }

    let accessTokenLifetime: TimeInterval = 30

    private let lock = NSLock()
    private var generation = 0
    private var validAccessToken: String?
    private var validRefreshToken: String?
    private var accessTokenExpiry = Date.distantPast
    private var failNextRefresh = false
    private var _stats = Stats()

    var stats: Stats { lock.withLock { _stats } }

    // MARK: - Controls

    /// Stands in for the browser login. A real app calls `PKCEFlow.authorize`.
    func login() -> (accessToken: String, refreshToken: String, expiresIn: TimeInterval) {
        lock.withLock { issueTokens() }
    }

    /// The server stops accepting the current access token before it expires
    /// (for example, a password change elsewhere), so the next requests get 401.
    func rejectCurrentAccessToken() { lock.withLock { validAccessToken = nil } }

    /// The refresh token is revoked: the next refresh fails with `invalid_grant`.
    func revokeRefreshToken() { lock.withLock { validRefreshToken = nil } }

    /// The next refresh fails with 503: a transient error that keeps the session.
    func failNextRefreshWithOutage() { lock.withLock { failNextRefresh = true } }

    func resetStats() { lock.withLock { _stats = Stats() } }

    // MARK: - Request handling

    func respond(to request: URLRequest) -> (status: Int, body: String) {
        lock.withLock {
            request.url?.host == Self.authHost ? token(request) : profile(request)
        }
    }

    private func profile(_ request: URLRequest) -> (Int, String) {
        let presented = request.value(forHTTPHeaderField: "Authorization")
        guard let validAccessToken, presented == "Bearer \(validAccessToken)", Date() < accessTokenExpiry else {
            _stats.rejected += 1
            return (401, #"{"error":"invalid_token"}"#)
        }
        _stats.accepted += 1
        return (200, #"{"name":"Ada"}"#)
    }

    private func token(_ request: URLRequest) -> (Int, String) {
        _stats.tokenCalls += 1
        if failNextRefresh {
            failNextRefresh = false
            return (503, "Service Unavailable")
        }
        let form = formFields(of: request)
        guard form["grant_type"] == "refresh_token", let presented = form["refresh_token"], presented == validRefreshToken else {
            return (400, #"{"error":"invalid_grant","error_description":"Unknown, revoked or already used refresh token"}"#)
        }
        let tokens = issueTokens()
        return (200, #"{"access_token":"\#(tokens.accessToken)","token_type":"Bearer","expires_in":\#(Int(tokens.expiresIn)),"refresh_token":"\#(tokens.refreshToken)"}"#)
    }

    /// Rotates both tokens; the previous ones stop working. Call with the lock held.
    private func issueTokens() -> (accessToken: String, refreshToken: String, expiresIn: TimeInterval) {
        generation += 1
        validAccessToken = "access-\(generation)-\(UUID().uuidString.prefix(8))"
        validRefreshToken = "refresh-\(generation)-\(UUID().uuidString.prefix(8))"
        accessTokenExpiry = Date().addingTimeInterval(accessTokenLifetime)
        return (validAccessToken!, validRefreshToken!, accessTokenLifetime)
    }

    private func formFields(of request: URLRequest) -> [String: String] {
        var body = request.httpBody ?? Data()
        if body.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
                body.append(buffer, count: count)
            }
        }
        let pairs = String(decoding: body, as: UTF8.self).split(separator: "&").map {
            $0.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
        }
        return Dictionary(pairs.map { ($0[0], $0.count > 1 ? $0[1] : "") }, uniquingKeysWith: { $1 })
    }
}

/// Routes requests for the mock hosts to ``MockServer`` after a short delay.
final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool {
        [MockServer.apiHost, MockServer.authHost].contains(request.url?.host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        // The token endpoint is slow, so many API calls pile up behind one refresh.
        let delay = request.url?.host == MockServer.authHost ? 0.8 : 0.15
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) { [self] in finish() }
    }

    private func finish() {
        let (status, body) = MockServer.shared.respond(to: request)
        let response = HTTPURLResponse(
            url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
