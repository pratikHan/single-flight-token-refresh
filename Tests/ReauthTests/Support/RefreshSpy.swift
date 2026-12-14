import Foundation
import Reauth

/// A fake token endpoint. It records every call, can hold refreshes until a
/// test releases them, and returns `access-N` / `refresh-N` for the Nth call.
actor RefreshSpy {
    struct Failure: Error, Equatable {}

    private(set) var receivedRefreshTokens: [String] = []
    private var isHeld: Bool
    private var held: [CheckedContinuation<Void, Never>] = []
    private var failNext = false
    private var rotates = true

    init(held: Bool = false) {
        isHeld = held
    }

    var callCount: Int { receivedRefreshTokens.count }

    nonisolated var refresher: Refresher {
        Refresher { try await self.refresh($0) }
    }

    func refresh(_ refreshToken: String) async throws -> Tokens {
        receivedRefreshTokens.append(refreshToken)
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
    func waitForCalls(_ count: Int) async {
        while callCount < count { await Task.yield() }
    }
}
