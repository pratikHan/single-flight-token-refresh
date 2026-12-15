import Foundation
import Reauth

/// A fake token endpoint. It records every call, can hold refreshes until a
/// test releases them, and returns `access-N` / `refresh-N` for the Nth call.
actor RefreshSpy {
    struct Failure: Error, Equatable {}
    /// What a rotating server returns for a refresh token it has already seen.
    struct InvalidGrant: Error, Equatable {}

    private(set) var receivedRefreshTokens: [String] = []
    private var isHeld: Bool
    private var held: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var upcomingErrors: [any Error] = []
    private var rotates = true
    private let rejectsReuse: Bool

    /// - Parameter rejectsReuse: behave like a server with strict refresh-token
    ///   rotation, failing any refresh token that was already used.
    init(held: Bool = false, rejectsReuse: Bool = false) {
        isHeld = held
        self.rejectsReuse = rejectsReuse
    }

    var callCount: Int { receivedRefreshTokens.count }

    /// Refresh tokens that were sent more than once.
    var reusedRefreshTokens: [String] {
        Dictionary(grouping: receivedRefreshTokens, by: { $0 }).filter { $0.value.count > 1 }.map(\.key)
    }

    nonisolated var refresher: Refresher {
        Refresher { try await self.refresh($0) }
    }

    func refresh(_ refreshToken: String) async throws -> Tokens {
        let isReuse = receivedRefreshTokens.contains(refreshToken)
        receivedRefreshTokens.append(refreshToken)
        let n = receivedRefreshTokens.count
        if isHeld {
            // Like a real network call, a held refresh stops when cancelled.
            let id = UUID()
            await withTaskCancellationHandler {
                await withCheckedContinuation { held[id] = $0 }
            } onCancel: {
                Task { await self.resume(id) }
            }
        }
        try Task.checkCancellation()
        if rejectsReuse && isReuse { throw InvalidGrant() }
        if !upcomingErrors.isEmpty { throw upcomingErrors.removeFirst() }
        return Tokens(accessToken: "access-\(n)", refreshToken: rotates ? "refresh-\(n)" : nil, expiresAt: nil)
    }

    private func resume(_ id: UUID) {
        held.removeValue(forKey: id)?.resume()
    }

    /// Lets held refreshes finish, and stops holding new ones.
    func release() {
        isHeld = false
        held.values.forEach { $0.resume() }
        held.removeAll()
    }

    /// The next refreshes fail with these errors, in order.
    func fail(with errors: any Error...) { upcomingErrors += errors }
    func failNextRefresh() { fail(with: Failure()) }
    func stopRotating() { rotates = false }

    /// Waits until `count` refreshes have started.
    nonisolated func waitForCalls(_ count: Int) async throws {
        try await waitUntil { await self.callCount >= count }
    }
}
