import Foundation

/// The source of the current time, injectable so tests can control expiry.
///
/// Token expiry is a wall-clock date, so this returns a `Date` rather than
/// using Swift's `Clock` protocol (which is also iOS 16+).
public struct AuthClock: Sendable {
    public var now: @Sendable () -> Date

    public init(now: @escaping @Sendable () -> Date) {
        self.now = now
    }

    /// The device's clock.
    public static let system = AuthClock { Date() }
}
