/// Errors thrown by ``AuthCoordinator``.
public enum AuthError: Error, Equatable, Sendable {
    /// There is no session: the user never logged in or has logged out.
    case notAuthenticated
    /// The session ended (logout, a new login, a terminal refresh failure or
    /// no refresh token) while the caller was waiting for a token.
    case sessionExpired
    /// The refresh took longer than ``AuthConfiguration/refreshTimeout``.
    case refreshTimedOut
    /// ``AuthenticatedSession`` refreshed after the server rejected the token,
    /// and the server rejected the new token too.
    case unauthorized
}
