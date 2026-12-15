import Foundation

/// Settings that control when tokens are refreshed and how failures are handled.
public struct AuthConfiguration: Sendable {
    /// Refresh this many seconds before the access token expires. Also
    /// absorbs clock skew between the device and the server.
    public var leeway: TimeInterval
    /// Give up on a refresh after this many seconds (a transient failure).
    /// `nil` waits as long as the refresher does. The refresher must stop
    /// when its task is cancelled, as `URLSession` does.
    public var refreshTimeout: TimeInterval?
    /// How many times to retry a refresh that failed with a transient error
    /// before giving up. Terminal errors are never retried.
    public var transientRetries: Int
    /// Delay before the first retry; it doubles for each further retry.
    public var retryDelay: TimeInterval
    /// Decides which refresh errors end the session.
    public var classifier: FailureClassifier
    public var clock: AuthClock
    /// Receives diagnostic messages. Tokens in them are always redacted.
    public var log: (@Sendable (String) -> Void)?

    public init(
        leeway: TimeInterval = 60,
        refreshTimeout: TimeInterval? = 30,
        transientRetries: Int = 0,
        retryDelay: TimeInterval = 1,
        classifier: FailureClassifier = .default,
        clock: AuthClock = .system,
        log: (@Sendable (String) -> Void)? = nil
    ) {
        self.leeway = leeway
        self.refreshTimeout = refreshTimeout
        self.transientRetries = transientRetries
        self.retryDelay = retryDelay
        self.classifier = classifier
        self.clock = clock
        self.log = log
    }
}
