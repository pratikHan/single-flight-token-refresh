import Foundation

/// A `URLSession` wrapper that adds the access token to requests for the
/// authorized hosts, and after a rejected token refreshes and retries once.
///
/// ```swift
/// let api = AuthenticatedSession(coordinator: auth, authorizedHosts: ["api.example.com"])
/// let (data, response) = try await api.data(for: URLRequest(url: profileURL))
/// ```
///
/// The token is only sent over HTTPS to hosts in `authorizedHosts` (exact,
/// case-insensitive match), and is removed when a redirect leaves them.
/// Every other request is sent unchanged.
public struct AuthenticatedSession: Sendable {
    public let coordinator: AuthCoordinator
    public let session: URLSession
    private let authorizedHosts: Set<String>
    private let headerName: String
    private let headerValue: @Sendable (String) -> String
    private let unauthorized: UnauthorizedRule

    /// - Parameters:
    ///   - coordinator: provides the tokens and runs the refreshes.
    ///   - authorizedHosts: the only hosts that receive the token.
    ///   - session: sends the requests.
    ///   - headerName: the header that carries the token.
    ///   - headerValue: formats the header value from the access token.
    ///   - unauthorized: which responses mean the token was rejected.
    public init(
        coordinator: AuthCoordinator,
        authorizedHosts: Set<String>,
        session: URLSession = .shared,
        headerName: String = "Authorization",
        headerValue: @escaping @Sendable (String) -> String = { "Bearer \($0)" },
        unauthorized: UnauthorizedRule = .status401
    ) {
        self.coordinator = coordinator
        self.session = session
        self.authorizedHosts = Set(authorizedHosts.map { $0.lowercased() })
        self.headerName = headerName
        self.headerValue = headerValue
        self.unauthorized = unauthorized
    }

    /// Pass `authorized: false` to skip the token, for example for the token
    /// endpoint itself or public endpoints.
    ///
    /// - Throws: ``AuthError/unauthorized`` if the token is rejected again
    ///   after a refresh, any ``AuthCoordinator`` error, or a `URLError`.
    public func data(for request: URLRequest, authorized: Bool = true) async throws -> (Data, URLResponse) {
        try await send(request, authorized: authorized, body: { $0 }, discard: { _ in }) {
            try await session.data(for: $0, delegate: $1)
        }
    }

    public func upload(for request: URLRequest, from body: Data, authorized: Bool = true) async throws -> (Data, URLResponse) {
        try await send(request, authorized: authorized, body: { $0 }, discard: { _ in }) {
            try await session.upload(for: $0, from: body, delegate: $1)
        }
    }

    /// The caller owns the returned file. The file of a rejected first
    /// attempt is deleted.
    public func download(for request: URLRequest, authorized: Bool = true) async throws -> (URL, URLResponse) {
        try await send(request, authorized: authorized, body: { _ in nil }, discard: { try? FileManager.default.removeItem(at: $0) }) {
            try await session.download(for: $0, delegate: $1)
        }
    }

    /// Whether `url` may receive the token.
    public func isAuthorized(_ url: URL?) -> Bool {
        guard let url, url.scheme?.lowercased() == "https", let host = url.host?.lowercased() else { return false }
        return authorizedHosts.contains(host)
    }

    // MARK: - Retry flow

    private func send<Body>(
        _ request: URLRequest,
        authorized: Bool,
        body: (Body) -> Data?,
        discard: (Body) -> Void,
        perform: (URLRequest, RedirectGuard) async throws -> (Body, URLResponse)
    ) async throws -> (Body, URLResponse) {
        let redirectGuard = RedirectGuard(headerName: headerName, isAuthorized: isAuthorized)
        guard authorized, isAuthorized(request.url) else {
            return try await perform(request, redirectGuard)
        }

        let token = try await coordinator.validToken()
        let first = try await perform(adding(token, to: request), redirectGuard)
        guard isRejected(first, body: body) else { return first }
        discard(first.0)

        // Refreshes only if nobody else has replaced `token` yet (FR-4).
        let fresh = try await coordinator.token(replacing: token)
        let second = try await perform(adding(fresh, to: request), redirectGuard)
        guard isRejected(second, body: body) else { return second }
        discard(second.0)
        // A fresh token was rejected too: refreshing again would loop (FR-5).
        throw AuthError.unauthorized
    }

    private func adding(_ token: String, to request: URLRequest) -> URLRequest {
        var request = request
        request.setValue(headerValue(token), forHTTPHeaderField: headerName)
        return request
    }

    private func isRejected<Body>(_ result: (Body, URLResponse), body: (Body) -> Data?) -> Bool {
        guard let response = result.1 as? HTTPURLResponse else { return false }
        return unauthorized.matches(response, body(result.0))
    }
}

/// Removes the token from a redirect that leaves the authorized hosts, since
/// `URLSession` copies request headers onto the redirected request.
private final class RedirectGuard: NSObject, URLSessionTaskDelegate, Sendable {
    let headerName: String
    let isAuthorized: @Sendable (URL?) -> Bool

    init(headerName: String, isAuthorized: @escaping @Sendable (URL?) -> Bool) {
        self.headerName = headerName
        self.isAuthorized = isAuthorized
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        guard !isAuthorized(request.url) else { return request }
        var request = request
        request.setValue(nil, forHTTPHeaderField: headerName)
        return request
    }
}
