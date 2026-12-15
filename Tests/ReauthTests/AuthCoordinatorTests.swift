import Foundation
import Testing
@testable import Reauth

@Suite(.timeLimit(.minutes(1)))
struct AuthCoordinatorTests {
    let clock = ManualClock()
    let store: any TokenStore = InMemoryTokenStore()

    func tokens(_ name: String, expiresIn: TimeInterval? = 3600) -> Tokens {
        Tokens(accessToken: "access-\(name)", refreshToken: "refresh-\(name)", expiresAt: expiresIn.map { clock.now.addingTimeInterval($0) })
    }

    func makeCoordinator(_ spy: RefreshSpy) -> AuthCoordinator {
        AuthCoordinator(store: store, refresher: spy.refresher, configuration: .init(clock: clock.authClock))
    }

    /// Starts a `validToken()` call and waits until it is waiting on a refresh.
    func startWaiting(_ auth: AuthCoordinator, spy: RefreshSpy) async throws -> Task<String, Error> {
        let task = Task { try await auth.validToken() }
        try await spy.waitForCalls(1)
        return task
    }

    // MARK: Basic token access

    @Test func freshTokenIsReturnedWithoutRefreshing() async throws {
        let spy = RefreshSpy()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a"))

        #expect(try await auth.validToken() == "access-a")
        #expect(await spy.callCount == 0)
    }

    @Test func tokensAreLoadedLazilyFromTheStore() async throws {
        try await store.save(tokens("stored"))
        let spy = RefreshSpy()

        #expect(try await makeCoordinator(spy).validToken() == "access-stored")
        #expect(await spy.callCount == 0)
    }

    @Test func logoutDuringTheFirstLoadIsNotUndoneByTheLoad() async throws {
        let store = HeldTokenStore(tokens: tokens("stored"))
        let auth = AuthCoordinator(store: store, refresher: RefreshSpy().refresher, configuration: .init(clock: clock.authClock))
        let caller = Task { try await auth.validToken() }
        try await store.waitForLoads(1)

        await auth.logout()
        await store.release()  // the load returns the tokens it read before the logout

        await #expect(throws: AuthError.notAuthenticated) { try await caller.value(timeout: 10) }
        await #expect(throws: AuthError.notAuthenticated) { try await auth.validToken() }
    }

    @Test func emptyStoreMeansNotAuthenticated() async throws {
        let spy = RefreshSpy()
        await #expect(throws: AuthError.notAuthenticated) { try await makeCoordinator(spy).validToken() }
        #expect(await spy.callCount == 0)
    }

    // MARK: Proactive refresh

    @Test func tokenInsideLeewayIsRefreshedAndRotatedTokenIsSaved() async throws {
        let spy = RefreshSpy()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 300))
        clock.advance(by: 250)  // 50 s left, inside the 60 s leeway

        #expect(try await auth.validToken() == "access-1")
        #expect(await spy.receivedRefreshTokens == ["refresh-a"])
        #expect(try await store.load()?.refreshToken == "refresh-1")
    }

    @Test func refreshTokenIsKeptWhenTheServerDoesNotRotate() async throws {
        let spy = RefreshSpy()
        await spy.stopRotating()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        _ = try await auth.validToken()
        #expect(try await store.load()?.refreshToken == "refresh-a")
    }

    @Test func missingRefreshTokenEndsTheSession() async throws {
        let auth = makeCoordinator(RefreshSpy())
        await auth.login(Tokens(accessToken: "a", refreshToken: nil, expiresAt: clock.now))

        await #expect(throws: AuthError.sessionExpired) { try await auth.validToken() }
        #expect(try await store.load() == nil)
        await #expect(throws: AuthError.notAuthenticated) { try await auth.validToken() }
    }

    // MARK: Single flight

    @Test func concurrentCallersShareOneRefresh() async throws {
        let spy = RefreshSpy(held: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        let callers = (0..<20).map { _ in Task { try await auth.validToken() } }
        try await spy.waitForCalls(1)
        await spy.release()

        for caller in callers {
            #expect(try await caller.value(timeout: 10) == "access-1")
        }
        #expect(await spy.callCount == 1)
        #expect(await auth.refreshCount == 1)
        #expect(await auth.coalescedCount == 19)
    }

    // MARK: Reactive refresh (401)

    @Test func rejectedTokenThatIsStillCurrentIsRefreshed() async throws {
        let spy = RefreshSpy()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a"))

        #expect(try await auth.token(replacing: "access-a") == "access-1")
        #expect(await spy.callCount == 1)
    }

    @Test func rejectedTokenThatWasAlreadyReplacedDoesNotRefresh() async throws {
        let spy = RefreshSpy()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a"))
        _ = try await auth.token(replacing: "access-a")  // refresh #1 → access-1

        // A request that was sent with the old token gets its 401 late.
        #expect(try await auth.token(replacing: "access-a") == "access-1")
        #expect(await spy.callCount == 1)
    }

    // MARK: Failures

    @Test func failedRefreshKeepsTokensSoTheNextCallRetries() async throws {
        let spy = RefreshSpy()
        await spy.failNextRefresh()
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        await #expect(throws: RefreshSpy.Failure()) { try await auth.validToken() }
        #expect(try await store.load() == tokens("a", expiresIn: 0))

        #expect(try await auth.validToken() == "access-2")
        #expect(await spy.receivedRefreshTokens == ["refresh-a", "refresh-a"])
    }

    // MARK: Session lifecycle

    @Test func logoutDuringRefreshFailsWaitersAndClearsTheStore() async throws {
        let spy = RefreshSpy(held: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))
        let waiter = try await startWaiting(auth, spy: spy)

        await auth.logout()
        await spy.release()

        await #expect(throws: AuthError.sessionExpired) { try await waiter.value(timeout: 10) }
        #expect(try await store.load() == nil)
        await #expect(throws: AuthError.notAuthenticated) { try await auth.validToken() }
    }

    @Test func refreshFromAnOldSessionCannotOverwriteANewLogin() async throws {
        let spy = RefreshSpy(held: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("userA", expiresIn: 0))
        let waiter = try await startWaiting(auth, spy: spy)

        await auth.login(tokens("userB"))
        await spy.release()

        await #expect(throws: AuthError.sessionExpired) { try await waiter.value(timeout: 10) }
        #expect(try await auth.validToken() == "access-userB")
        #expect(try await store.load() == tokens("userB"))
    }

    // MARK: Cancellation

    @Test func cancelledWaiterStopsWaitingWhileTheRefreshContinues() async throws {
        let spy = RefreshSpy(held: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))
        let starter = try await startWaiting(auth, spy: spy)
        let other = Task { try await auth.validToken() }
        try await waitUntil { await auth.coalescedCount >= 1 }

        starter.cancel()  // the caller that started the refresh gives up
        await #expect(throws: CancellationError.self) { try await starter.value(timeout: 10) }

        await spy.release()
        #expect(try await other.value(timeout: 10) == "access-1")
        #expect(await spy.callCount == 1)
    }
}
