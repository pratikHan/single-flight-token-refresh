import Foundation
import Reauth

/// A clock that only moves when a test tells it to. `sleep` suspends until
/// `advance(by:)` moves the clock past the deadline, so timeouts and retry
/// delays run instantly and in a controlled order.
final class ManualClock: @unchecked Sendable {
    private struct Sleeper {
        let deadline: Date
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Date
    private var sleepers: [UUID: Sleeper] = [:]
    private var requestedSleeps: [TimeInterval] = []

    init(_ start: Date = Date(timeIntervalSince1970: 1_000_000)) {
        current = start
    }

    var now: Date {
        lock.withLock { current }
    }

    /// Every duration passed to `sleep`, in order.
    var sleepRequests: [TimeInterval] {
        lock.withLock { requestedSleeps }
    }

    var pendingSleepCount: Int {
        lock.withLock { sleepers.count }
    }

    func advance(by seconds: TimeInterval) {
        let due = lock.withLock {
            current.addTimeInterval(seconds)
            let due = sleepers.filter { $0.value.deadline <= current }
            due.keys.forEach { sleepers[$0] = nil }
            return due.values.map(\.continuation)
        }
        due.forEach { $0.resume() }
    }

    func sleep(_ seconds: TimeInterval) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.withLock {
                    requestedSleeps.append(seconds)
                    let deadline = current.addingTimeInterval(seconds)
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else if deadline <= current {
                        continuation.resume()
                    } else {
                        sleepers[id] = Sleeper(deadline: deadline, continuation: continuation)
                    }
                }
            }
        } onCancel: {
            lock.withLock { sleepers.removeValue(forKey: id) }?
                .continuation.resume(throwing: CancellationError())
        }
    }

    var authClock: AuthClock {
        AuthClock(now: { self.now }, sleep: { try await self.sleep($0) })
    }
}
