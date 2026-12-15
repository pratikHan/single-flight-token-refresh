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
    private var held: [CheckedContinuation<Void, Never>] = []
    private var failNext = false
    private var rotates = true
    private let rejectsReuse: Bool

    /// - Parameter rejectsReuse: behave like a server with strict refresh-token
    ///   rotation, failing any refresh token that was already used.
    init(held: Bool = false, rejectsReuse: Bool = false) {
        isHeld = held
        self.rejectsReuse = rejectsReuse
    }

    var callCount: Int { receivedRefreshTokens.count }

    nonisolated var refresher: Refresher {
        Refresher { try await self.refresh($0) }
    }

    /// Refresh tokens that were sent more than once.
    var reusedRefreshTokens: [String] {
        Dictionary(grouping: receivedRefreshTokens, by: { $0 }).filter { $0.value.count > 1 }.map(\.key)
    }

    func refresh(_ refreshToken: String) async throws -> Tokens {
        let isReuse = receivedRefreshTokens.contains(refreshToken)
        receivedRefreshTokens.append(refreshToken)
        if rejectsReuse && isReuse { throw InvalidGrant() }
        let n = receivedRefreshTokens.count
        if isHeld {
            await withCheckedContinuation { held.append($0) }
        }
        try Task.checkCancellation()
        if failNext {
            failNext = false
            throw Failure()
        }
        return Tokens(accessToken: "access-\(n)", refreshToken: rotates ? "refresh-\(n)" : nil, expiresAt: nil)
    }

    /// Lets held refreshes finish, and stops holding new ones.
    func release() {
        isHeld = false
        held.forEach { $0.resume() }
        held.removeAll()
    }

    func failNextRefresh() { failNext = true }
    func stopRotating() { rotates = false }

    /// Waits until `count` refreshes have started.
    nonisolated func waitForCalls(_ count: Int) async throws {
        try await waitUntil { await self.callCount >= count }
    }
}
