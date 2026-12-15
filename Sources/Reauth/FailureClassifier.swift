/// Whether a failed refresh ends the session.
public enum RefreshFailureKind: Sendable, Equatable {
    /// Might work next time (offline, timeout, server error). Tokens are kept.
    case transient
    /// The refresh token is no longer accepted. The user is logged out.
    case terminal
}

/// An error response from the token endpoint. Refreshers should throw this
/// for non-2xx responses so the default classifier can recognise them.
public struct TokenEndpointError: Error, Equatable, Sendable {
    public var statusCode: Int
    /// The OAuth `error` code, such as `invalid_grant`.
    public var code: String?
    /// The OAuth `error_description`, if any.
    public var message: String?

    public init(statusCode: Int, code: String? = nil, message: String? = nil) {
        self.statusCode = statusCode
        self.code = code
        self.message = message
    }
}

/// Decides whether a refresh error is transient or terminal.
public struct FailureClassifier: Sendable {
    public var classify: @Sendable (any Error) -> RefreshFailureKind

    public init(_ classify: @escaping @Sendable (any Error) -> RefreshFailureKind) {
        self.classify = classify
    }

    /// Terminal: a ``TokenEndpointError`` with status 400 or 401, or with the
    /// code `invalid_grant` or `invalid_client`. Everything else is transient,
    /// because logging out by mistake is worse than one failed request.
    public static let `default` = FailureClassifier { error in
        guard let error = error as? TokenEndpointError else { return .transient }
        let terminalCodes: Set = ["invalid_grant", "invalid_client"]
        if [400, 401].contains(error.statusCode) || error.code.map(terminalCodes.contains) == true {
            return .terminal
        }
        return .transient
    }
}
