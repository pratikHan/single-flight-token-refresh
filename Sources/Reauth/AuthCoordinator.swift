import Foundation

/// Owns the session and hands out valid access tokens.
///
/// Any number of concurrent callers share **at most one** refresh: the first
/// caller that needs one starts a `Task`, and everyone else awaits that same
/// task. Because an actor can run other calls while one is suspended at an
/// `await`, every method checks the state again after each `await`.
public actor AuthCoordinator {
    private enum State {
        /// Tokens haven't been read from the store yet.
        case unloaded
        case unauthenticated
        case authenticated(Tokens, session: UInt64)
        case refreshing(Task<Tokens, Error>, session: UInt64)
    }

    private let store: any TokenStore
    private let refresher: Refresher
    private let configuration: AuthConfiguration

    private var state = State.unloaded
    /// Each login gets a new session ID, so a late refresh result from an
    /// earlier session can be recognised and dropped.
    private var lastSessionID: UInt64 = 0
    /// Store writes run one after another, in the order the actor decided on
    /// them, so a slow save can never land after a later clear.
    private var lastStoreWrite: Task<Void, Never>?

    /// Number of refreshes started.
    public private(set) var refreshCount = 0
    /// Number of callers that joined a refresh another caller had started.
    public private(set) var coalescedCount = 0

    public init(store: any TokenStore, refresher: Refresher, configuration: AuthConfiguration = .init()) {
        self.store = store
        self.refresher = refresher
        self.configuration = configuration
    }

    // MARK: - Tokens

    /// Returns an access token that isn't expiring within the configured
    /// leeway, refreshing first if needed.
    ///
    /// - Throws: ``AuthError/notAuthenticated`` without any network call when
    ///   there is no session, or the refresh error. If the calling task is
    ///   cancelled it stops waiting, but the shared refresh continues.
    public func validToken() async throws -> String {
        try await loadIfNeeded()
        switch state {
        case .unloaded, .unauthenticated:
            throw AuthError.notAuthenticated
        case .authenticated(let tokens, let session):
            guard tokens.needsRefresh(at: configuration.clock.now(), leeway: configuration.leeway) else {
                return tokens.accessToken
            }
            return try await refresh(from: tokens, session: session)
        case .refreshing(let task, _):
            return try await join(task)
        }
    }

    /// Call when the server rejected `rejectedToken` (for example with a 401).
    ///
    /// If the current token is different, another caller already refreshed and
    /// it is returned immediately. Otherwise this refreshes (sharing any refresh
    /// already in flight) and returns the new token.
    public func token(replacing rejectedToken: String) async throws -> String {
        try await loadIfNeeded()
        switch state {
        case .unloaded, .unauthenticated:
            throw AuthError.notAuthenticated
        case .authenticated(let tokens, let session):
            guard tokens.accessToken == rejectedToken else { return tokens.accessToken }
            return try await refresh(from: tokens, session: session)
        case .refreshing(let task, _):
            return try await join(task)
        }
    }

    // MARK: - Session lifecycle

    /// Starts a new session. Any refresh from the previous session is dropped
    /// and its waiters get ``AuthError/sessionExpired``.
    public func login(_ tokens: Tokens) async {
        cancelRefresh()
        lastSessionID += 1
        state = .authenticated(tokens, session: lastSessionID)
        await persist { try await $0.save(tokens) }
    }

    /// Ends the session and clears the store. Waiters of an in-flight refresh
    /// get ``AuthError/sessionExpired``.
    public func logout() async {
        cancelRefresh()
        state = .unauthenticated
        await persist { try await $0.clear() }
    }

    // MARK: - Refresh

    private func refresh(from tokens: Tokens, session: UInt64) async throws -> String {
        guard let refreshToken = tokens.refreshToken else {
            await logout()
            throw AuthError.sessionExpired
        }
        // No `await` between reading the state and setting `.refreshing`, so no
        // other caller can slip in and start a second refresh.
        refreshCount += 1
        let task = Task { try await self.performRefresh(using: refreshToken, from: tokens, session: session) }
        state = .refreshing(task, session: session)
        return try await waitForValue(of: task)
    }

    private func join(_ task: Task<Tokens, Error>) async throws -> String {
        coalescedCount += 1
        return try await waitForValue(of: task)
    }

    /// Runs inside the shared refresh task; its result (or error) is what
    /// every waiter receives.
    private func performRefresh(using refreshToken: String, from old: Tokens, session: UInt64) async throws -> Tokens {
        let result: Result<Tokens, Error>
        do {
            result = .success(try await refresher.refresh(refreshToken))
        } catch {
            result = .failure(error)
        }

        // Reentrancy check: logout or login may have run while we were suspended.
        guard isCurrentRefresh(session) else { throw AuthError.sessionExpired }

        switch result {
        case .success(let response):
            let tokens = Tokens(
                accessToken: response.accessToken,
                refreshToken: response.refreshToken ?? old.refreshToken,
                expiresAt: response.expiresAt
            )
            state = .authenticated(tokens, session: session)
            // Save the rotated refresh token before any waiter wakes up.
            await persist { try await $0.save(tokens) }
            guard isCurrent(session) else { throw AuthError.sessionExpired }
            return tokens
        case .failure(let error):
            // Keep the old tokens so the next call can try again.
            state = .authenticated(old, session: session)
            throw error
        }
    }

    private func isCurrentRefresh(_ session: UInt64) -> Bool {
        if case .refreshing(_, session) = state { return true }
        return false
    }

    private func isCurrent(_ session: UInt64) -> Bool {
        switch state {
        case .authenticated(_, session), .refreshing(_, session): return true
        default: return false
        }
    }

    private func cancelRefresh() {
        if case .refreshing(let task, _) = state { task.cancel() }
    }

    /// Waits for the shared refresh. If the *calling* task is cancelled, only
    /// this caller stops waiting; the refresh keeps running for the others.
    ///
    /// `task.value` alone would ignore the caller's cancellation, and
    /// cancelling `task` would affect every waiter. `AsyncThrowingStream`
    /// ends its iteration as soon as the iterating task is cancelled.
    private nonisolated func waitForValue(of task: Task<Tokens, Error>) async throws -> String {
        let stream = AsyncThrowingStream<Tokens, Error> { continuation in
            Task {
                do {
                    continuation.yield(try await task.value)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
        }
        for try await tokens in stream {
            return tokens.accessToken
        }
        throw CancellationError()
    }

    // MARK: - Store

    /// Reads tokens from the store the first time they're needed (FR-22).
    private func loadIfNeeded() async throws {
        guard case .unloaded = state else { return }
        let tokens = try await store.load()
        // Reentrancy check: another caller may have finished loading, or
        // login/logout may have run, while we were suspended. Their state wins.
        guard case .unloaded = state else { return }
        if let tokens {
            lastSessionID += 1
            state = .authenticated(tokens, session: lastSessionID)
        } else {
            state = .unauthenticated
        }
    }

    /// Queues a store write behind the previous one and waits for it.
    ///
    /// Failures are ignored: the in-memory state is still correct, and the
    /// next save writes the latest tokens again.
    private func persist(_ write: @escaping @Sendable (any TokenStore) async throws -> Void) async {
        let previous = lastStoreWrite
        let task = Task { [store] in
            await previous?.value
            try? await write(store)
        }
        lastStoreWrite = task
        await task.value
    }
}
