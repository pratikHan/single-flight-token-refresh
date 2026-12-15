/// Something that happened to the session. See ``AuthCoordinator/events()``.
///
/// Events never carry tokens, so they are safe to log or send to analytics.
public enum AuthEvent: Sendable, Equatable {
    case loggedIn
    /// The app called ``AuthCoordinator/logout()``.
    case loggedOut
    case refreshStarted
    case refreshSucceeded
    case refreshFailed(RefreshFailureKind)
    /// The session ended without the app asking: a terminal refresh failure
    /// or a missing refresh token. Emitted once, however many requests were
    /// waiting. Typically answered by showing the login screen.
    case sessionExpired
}
