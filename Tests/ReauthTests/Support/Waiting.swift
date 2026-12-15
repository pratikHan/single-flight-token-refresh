import Foundation

/// Thrown when a test waits longer than its timeout. A broken coordinator can
/// leave callers waiting forever; these helpers turn that hang into a failure.
struct TimedOut: Error {}

/// Polls `condition` until it is true.
func waitUntil(timeout seconds: Double = 10, _ condition: () async -> Bool) async throws {
    let deadline = Date().addingTimeInterval(seconds)
    while await !condition() {
        try Task.checkCancellation()
        guard Date() < deadline else { throw TimedOut() }
        await Task.yield()
    }
}

extension Task where Failure == Error {
    /// Like `value`, but throws `TimedOut` instead of waiting forever.
    ///
    /// `value` ignores cancellation, so a test awaiting a stuck task would hang
    /// the whole test run. The stream ends at whichever comes first.
    func value(timeout seconds: Double = 10) async throws -> Success {
        let stream = AsyncThrowingStream<Success, Error> { continuation in
            Task<Void, Never> {
                do {
                    continuation.yield(try await self.value)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            Task<Void, Never> {
                try? await Task<Never, Never>.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                continuation.finish(throwing: TimedOut())
            }
        }
        for try await value in stream { return value }
        throw Swift.CancellationError()
    }
}
