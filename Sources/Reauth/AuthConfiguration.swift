import Foundation

/// Settings that control when tokens are refreshed.
public struct AuthConfiguration: Sendable {
    /// Refresh this many seconds before the access token expires. Also
    /// absorbs clock skew between the device and the server.
    public var leeway: TimeInterval
    public var clock: AuthClock

    public init(leeway: TimeInterval = 60, clock: AuthClock = .system) {
        self.leeway = leeway
        self.clock = clock
    }
}
