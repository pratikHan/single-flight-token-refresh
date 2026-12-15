import Foundation

/// The source of the current time and of delays, injectable so tests can
/// control expiry, timeouts and retry backoff without real waiting.
///
/// Token expiry is a wall-clock date, so this returns a `Date` rather than
/// using Swift's `Clock` protocol (which is also iOS 16+).
public struct AuthClock: Sendable {
    public var now: @Sendable () -> Date
    /// Suspends for the given number of seconds. Must throw when the calling
    /// task is cancelled.
    public var sleep: @Sendable (_ seconds: TimeInterval) async throws -> Void

    public init(
        now: @escaping @Sendable () -> Date,
        sleep: @escaping @Sendable (_ seconds: TimeInterval) async throws -> Void = { seconds in
            try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
        }
    ) {
        self.now = now
        self.sleep = sleep
    }

    /// The device's clock.
    public static let system = AuthClock { Date() }
}
