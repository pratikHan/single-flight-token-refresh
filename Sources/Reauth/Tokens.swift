import Foundation

/// An access token, its optional refresh token, and when the access token expires.
///
/// `description`, `debugDescription` and `dump()` never print the secrets:
/// only the last 4 characters of long tokens are shown.
public struct Tokens: Sendable, Equatable, Codable {
    public var accessToken: String
    public var refreshToken: String?
    /// When the access token expires. `nil` means unknown: the token is
    /// treated as valid until the server answers with a 401.
    public var expiresAt: Date?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
    }

    /// Creates tokens from a token response's relative `expires_in`.
    ///
    /// `expiresIn` is turned into an absolute date using `receivedAt`. If it is
    /// missing, the `exp` claim of a JWT access token is used instead (without
    /// verifying the signature). If neither is available, `expiresAt` is `nil`.
    public init(
        accessToken: String,
        refreshToken: String?,
        expiresIn: TimeInterval?,
        receivedAt: Date
    ) {
        self.init(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: expiresIn.map { receivedAt.addingTimeInterval($0) }
                ?? JWT.expirationDate(of: accessToken)
        )
    }

    /// Whether the access token expires within `leeway` seconds of `now` (or already has).
    ///
    /// Returns `false` when the expiry is unknown.
    public func needsRefresh(at now: Date, leeway: TimeInterval) -> Bool {
        guard let expiresAt else { return false }
        return now >= expiresAt.addingTimeInterval(-leeway)
    }
}

extension Tokens: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public var description: String {
        let refresh = refreshToken.map(Redaction.redact) ?? "nil"
        let expiry = expiresAt.map { "\($0)" } ?? "unknown"
        return "Tokens(accessToken: \(Redaction.redact(accessToken)), refreshToken: \(refresh), expiresAt: \(expiry))"
    }

    public var debugDescription: String { description }

    public var customMirror: Mirror {
        Mirror(self, children: [
            "accessToken": Redaction.redact(accessToken),
            "refreshToken": refreshToken.map(Redaction.redact) as Any,
            "expiresAt": expiresAt as Any,
        ])
    }
}
