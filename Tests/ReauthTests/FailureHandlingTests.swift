import Foundation
import Testing
@testable import Reauth

@Suite struct FailureClassifierTests {
    struct SomeError: Error {}

    @Test(arguments: [
        (TokenEndpointError(statusCode: 400, code: "invalid_grant"), RefreshFailureKind.terminal),
        (TokenEndpointError(statusCode: 401, code: "invalid_client"), .terminal),
        (TokenEndpointError(statusCode: 400), .terminal),
        (TokenEndpointError(statusCode: 401), .terminal),
        (TokenEndpointError(statusCode: 403, code: "invalid_grant"), .terminal),
        (TokenEndpointError(statusCode: 500), .transient),
        (TokenEndpointError(statusCode: 503, code: "temporarily_unavailable"), .transient),
        (TokenEndpointError(statusCode: 429), .transient),
        (TokenEndpointError(statusCode: 403), .transient),
    ])
    func tokenEndpointErrors(error: TokenEndpointError, expected: RefreshFailureKind) {
        #expect(FailureClassifier.default.classify(error) == expected)
    }

    @Test(arguments: [
        URLError(.notConnectedToInternet) as any Error,
        URLError(.timedOut),
        URLError(.cancelled),
        AuthError.refreshTimedOut,
        CancellationError(),
        SomeError(),
    ])
    func everythingElseIsTransient(error: any Error) {
        #expect(FailureClassifier.default.classify(error) == .transient)
    }
}

@Suite(.timeLimit(.minutes(1)))
struct FailureHandlingTests {
    let clock = ManualClock()
    let store: any TokenStore = InMemoryTokenStore()

    func tokens(_ name: String, expiresIn: TimeInterval? = 3600) -> Tokens {
        Tokens(accessToken: "access-\(name)", refreshToken: "refresh-\(name)", expiresAt: expiresIn.map { clock.now.addingTimeInterval($0) })
    }

    func makeCoordinator(
        _ spy: RefreshSpy,
        refreshTimeout: TimeInterval? = nil,
        transientRetries: Int = 0,
        classifier: FailureClassifier = .default,
        log: (@Sendable (String) -> Void)? = nil
    ) -> AuthCoordinator {
        AuthCoordinator(store: store, refresher: spy.refresher, configuration: .init(
            refreshTimeout: refreshTimeout,
            transientRetries: transientRetries,
            classifier: classifier,
            clock: clock.authClock,
            log: log
        ))
    }

    /// Collects events from `stream` until (and including) the `occurrence`th `last`.
    func collect(_ stream: AsyncStream<AuthEvent>, through last: AuthEvent, occurrence: Int = 1) -> Task<[AuthEvent], Error> {
        Task {
            var events: [AuthEvent] = []
            for await event in stream {
                events.append(event)
                if events.filter({ $0 == last }).count == occurrence { break }
            }
            return events
        }
    }

    // MARK: Terminal failures

    @Test func terminalFailureLogsOutEveryWaiterWithOneEvent() async throws {
        let spy = RefreshSpy(held: true)
        await spy.fail(with: TokenEndpointError(statusCode: 400, code: "invalid_grant"))
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))
        let events = collect(await auth.events(), through: .loggedIn)

        let waiters = (0..<100).map { _ in Task { try await auth.validToken() } }
        try await waitUntil { await auth.coalescedCount == 99 }
        await spy.release()

        for waiter in waiters {
            await #expect(throws: AuthError.sessionExpired) { try await waiter.value(timeout: 10) }
        }
        #expect(try await store.load() == nil)
        await #expect(throws: AuthError.notAuthenticated) { try await auth.validToken() }
        #expect(await spy.callCount == 1)  // no network call once logged out

        await auth.login(tokens("b"))  // marks the end of the events we care about
        #expect(try await events.value(timeout: 10) == [
            .refreshStarted, .refreshFailed(.terminal), .sessionExpired, .loggedIn,
        ])
    }

    @Test func missingRefreshTokenEmitsSessionExpired() async throws {
        let auth = makeCoordinator(RefreshSpy())
        await auth.login(Tokens(accessToken: "a", refreshToken: nil, expiresAt: clock.now))
        let events = collect(await auth.events(), through: .loggedIn)

        await #expect(throws: AuthError.sessionExpired) { try await auth.validToken() }
        await auth.login(tokens("b"))
        #expect(try await events.value(timeout: 10) == [.sessionExpired, .loggedIn])
    }

    @Test func customClassifierCanMakeAnyErrorTerminal() async throws {
        let spy = RefreshSpy()
        await spy.failNextRefresh()
        let auth = makeCoordinator(spy, classifier: FailureClassifier { $0 is RefreshSpy.Failure ? .terminal : .transient })
        await auth.login(tokens("a", expiresIn: 0))

        await #expect(throws: AuthError.sessionExpired) { try await auth.validToken() }
        #expect(try await store.load() == nil)
    }

    // MARK: Transient failures

    @Test func transientFailureKeepsTheSessionAndEveryWaiterGetsTheError() async throws {
        let spy = RefreshSpy(held: true)
        await spy.fail(with: URLError(.notConnectedToInternet))
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))
        let events = collect(await auth.events(), through: .refreshSucceeded)

        let waiters = (0..<100).map { _ in Task { try await auth.validToken() } }
        try await waitUntil { await auth.coalescedCount == 99 }
        await spy.release()

        for waiter in waiters {
            await #expect(throws: URLError(.notConnectedToInternet)) { try await waiter.value(timeout: 10) }
        }
        #expect(try await store.load() == tokens("a", expiresIn: 0))

        // The next call tries again with the same refresh token.
        #expect(try await auth.validToken() == "access-2")
        #expect(await spy.receivedRefreshTokens == ["refresh-a", "refresh-a"])
        #expect(try await events.value(timeout: 10) == [
            .refreshStarted, .refreshFailed(.transient), .refreshStarted, .refreshSucceeded,
        ])
    }

    @Test func unknownErrorsAreTreatedAsTransient() async throws {
        let spy = RefreshSpy()
        await spy.failNextRefresh()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        await #expect(throws: RefreshSpy.Failure()) { try await auth.validToken() }
        #expect(try await auth.validToken() == "access-2")
    }

    // MARK: Retry with backoff

    @Test func transientFailuresAreRetriedWithDoublingDelays() async throws {
        let spy = RefreshSpy()
        await spy.fail(with: URLError(.timedOut), URLError(.networkConnectionLost))
        let auth = makeCoordinator(spy, transientRetries: 3)
        await auth.login(tokens("a", expiresIn: 0))
        let events = collect(await auth.events(), through: .refreshSucceeded)

        let caller = Task { try await auth.validToken() }
        try await waitUntil { clock.pendingSleepCount == 1 }
        #expect(clock.sleepRequests == [1])
        clock.advance(by: 1)
        try await waitUntil { clock.pendingSleepCount == 1 }
        #expect(clock.sleepRequests == [1, 2])
        clock.advance(by: 2)

        #expect(try await caller.value(timeout: 10) == "access-3")
        #expect(await spy.callCount == 3)
        // Retries happen inside one refresh: one start, one success.
        #expect(try await events.value(timeout: 10) == [.refreshStarted, .refreshSucceeded])
    }

    @Test func retriesStopAfterTheConfiguredCount() async throws {
        let spy = RefreshSpy()
        await spy.fail(with: URLError(.timedOut), URLError(.timedOut), URLError(.timedOut))
        let auth = makeCoordinator(spy, transientRetries: 2)
        await auth.login(tokens("a", expiresIn: 0))

        let caller = Task { try await auth.validToken() }
        for delay in [1.0, 2.0] {
            try await waitUntil { clock.pendingSleepCount == 1 }
            clock.advance(by: delay)
        }
        await #expect(throws: URLError(.timedOut)) { try await caller.value(timeout: 10) }
        #expect(await spy.callCount == 3)
        #expect(try await store.load() != nil)
    }

    @Test func terminalFailuresAreNeverRetried() async throws {
        let spy = RefreshSpy()
        await spy.fail(with: TokenEndpointError(statusCode: 400, code: "invalid_grant"))
        let auth = makeCoordinator(spy, transientRetries: 3)
        await auth.login(tokens("a", expiresIn: 0))

        await #expect(throws: AuthError.sessionExpired) { try await auth.validToken() }
        #expect(await spy.callCount == 1)
        #expect(clock.sleepRequests.isEmpty)
    }

    @Test func logoutDuringABackoffDelayStopsTheRetries() async throws {
        let spy = RefreshSpy()
        await spy.fail(with: URLError(.timedOut))
        let auth = makeCoordinator(spy, transientRetries: 3)
        await auth.login(tokens("a", expiresIn: 0))

        let caller = Task { try await auth.validToken() }
        try await waitUntil { clock.pendingSleepCount == 1 }
        await auth.logout()  // cancels the refresh task, which ends the sleep

        await #expect(throws: AuthError.sessionExpired) { try await caller.value(timeout: 10) }
        #expect(await spy.callCount == 1)
    }

    // MARK: Timeout

    @Test func slowRefreshTimesOutAsATransientFailure() async throws {
        let spy = RefreshSpy(held: true)
        let auth = makeCoordinator(spy, refreshTimeout: 30)
        let original = tokens("a", expiresIn: 0)
        await auth.login(original)

        let caller = Task { try await auth.validToken() }
        try await spy.waitForCalls(1)
        try await waitUntil { clock.pendingSleepCount == 1 }
        clock.advance(by: 29)
        #expect(clock.pendingSleepCount == 1)  // not yet
        clock.advance(by: 1)

        await #expect(throws: AuthError.refreshTimedOut) { try await caller.value(timeout: 10) }
        #expect(try await store.load() == original)  // still logged in

        await spy.release()
        #expect(try await auth.validToken() == "access-2")
    }

    @Test func fastRefreshCancelsTheTimeout() async throws {
        let auth = makeCoordinator(RefreshSpy(), refreshTimeout: 30)
        await auth.login(tokens("a", expiresIn: 0))

        #expect(try await auth.validToken() == "access-1")
        #expect(clock.pendingSleepCount == 0)
    }

    // MARK: Events

    @Test func loginAndLogoutEventsAreSentToEverySubscriber() async throws {
        let auth = makeCoordinator(RefreshSpy())
        let first = collect(await auth.events(), through: .loggedIn, occurrence: 2)
        let second = collect(await auth.events(), through: .loggedIn, occurrence: 2)

        await auth.login(tokens("a"))
        await auth.logout()
        await auth.logout()  // already logged out: no second event
        await auth.login(tokens("b"))  // marks the end

        #expect(try await first.value(timeout: 10) == [.loggedIn, .loggedOut, .loggedIn])
        #expect(try await second.value(timeout: 10) == [.loggedIn, .loggedOut, .loggedIn])
    }

    @Test func explicitLogoutIsNotReportedAsSessionExpired() async throws {
        let auth = makeCoordinator(RefreshSpy())
        await auth.login(tokens("a"))
        let events = collect(await auth.events(), through: .loggedIn)

        await auth.logout()
        await auth.login(tokens("b"))
        #expect(try await events.value(timeout: 10) == [.loggedOut, .loggedIn])
    }

    // MARK: Logging

    @Test func logMessagesNeverContainTokens() async throws {
        let lines = LogRecorder()
        let spy = RefreshSpy()
        await spy.fail(with: URLError(.timedOut))
        let auth = makeCoordinator(spy, transientRetries: 1, log: lines.record)
        let secret = Tokens(accessToken: "SECRET-ACCESS-TOKEN-1234", refreshToken: "SECRET-REFRESH-TOKEN-abcd", expiresAt: clock.now)

        await auth.login(secret)
        let caller = Task { try await auth.validToken() }
        try await waitUntil { clock.pendingSleepCount == 1 }
        clock.advance(by: 1)
        _ = try await caller.value(timeout: 10)
        await auth.logout()

        #expect(lines.all.count >= 5)
        #expect(lines.all.allSatisfy { !$0.contains("SECRET") })
        #expect(lines.all.contains { $0.contains("•••abcd") })  // refresh token, redacted
    }

    @Test func storeWriteFailuresAreLogged() async throws {
        let lines = LogRecorder()
        let auth = AuthCoordinator(
            store: FailingTokenStore(),
            refresher: RefreshSpy().refresher,
            configuration: .init(clock: clock.authClock, log: lines.record)
        )

        await auth.login(tokens("a"))
        #expect(try await auth.validToken() == "access-a")  // memory is still correct
        #expect(lines.all.contains { $0.hasPrefix("Token store write failed") })
    }
}

/// Collects log lines from any thread.
final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var all: [String] { lock.withLock { lines } }

    func record(_ line: String) {
        lock.withLock { lines.append(line) }
    }
}

/// A store whose writes always fail, like a locked Keychain.
struct FailingTokenStore: TokenStore {
    struct WriteFailed: Error {}

    func load() async throws -> Tokens? { nil }
    func save(_ tokens: Tokens) async throws { throw WriteFailed() }
    func clear() async throws { throw WriteFailed() }
}
