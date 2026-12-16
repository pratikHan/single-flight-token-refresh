import Foundation

/// Decides whether a response means the access token was rejected, which
/// makes ``AuthenticatedSession`` refresh and retry once.
public struct UnauthorizedRule: Sendable {
    /// The body is `nil` for downloads, whose body is in a file.
    public var matches: @Sendable (HTTPURLResponse, Data?) -> Bool

    public init(_ matches: @escaping @Sendable (HTTPURLResponse, Data?) -> Bool) {
        self.matches = matches
    }

    /// Any of these status codes.
    public static func statusCodes(_ codes: Set<Int>) -> UnauthorizedRule {
        UnauthorizedRule { response, _ in codes.contains(response.statusCode) }
    }

    /// HTTP 401. The default.
    public static let status401 = statusCodes([401])

    /// A `WWW-Authenticate: Bearer error="invalid_token"` challenge (RFC 6750),
    /// whatever the status code.
    public static let invalidTokenChallenge = UnauthorizedRule { response, _ in
        let challenge = response.value(forHTTPHeaderField: "WWW-Authenticate")?.lowercased() ?? ""
        return challenge.hasPrefix("bearer") && challenge.contains("invalid_token")
    }
}
