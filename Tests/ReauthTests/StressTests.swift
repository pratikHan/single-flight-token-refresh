import Foundation
import Testing
@testable import Reauth

/// NFR-4: large numbers of concurrent callers, run under Thread Sanitizer in CI.
@Suite(.timeLimit(.minutes(1)))
struct StressTests {
    let clock = ManualClock()
    let store: any TokenStore = InMemoryTokenStore()

    func tokens(_ name: String, expiresIn: TimeInterval? = 3600) -> Tokens {
        Tokens(accessToken: "access-\(name)", refreshToken: "refresh-\(name)", expiresAt: expiresIn.map { clock.now.addingTimeInterval($0) })
    }

    func makeCoordinator(_ spy: RefreshSpy) -> AuthCoordinator {
        AuthCoordinator(store: store, refresher: spy.refresher, configuration: .init(clock: clock.authClock))
    }

    /// Waits until `count` callers have joined the refresh in flight.
    func waitForJoiners(_ auth: AuthCoordinator, _ count: Int) async throws {
        try await waitUntil { await auth.coalescedCount >= count }
    }

    // MARK: Exactly one refresh

    @Test(arguments: [100, 1_000])
    func expiredTokenWithManyCallersRefreshesExactlyOnce(callers: Int) async throws {
        let spy = RefreshSpy(held: true, rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        let tasks = (0..<callers).map { _ in Task { try await auth.validToken() } }
        // Hold the refresh until every caller is waiting on it, so they all overlap.
        try await waitForJoiners(auth, callers - 1)
        await spy.release()

        for task in tasks {
            #expect(try await task.value(timeout: 10) == "access-1")
        }
        #expect(await spy.callCount == 1)
        #expect(await auth.refreshCount == 1)
        #expect(await auth.coalescedCount == callers - 1)
    }

    @Test func callersRacingAnUnheldRefreshStillCauseOneRefresh() async throws {
        // Without holding, some callers arrive after the refresh has finished and
        // get the new token directly. Either way there must be one refresh.
        let spy = RefreshSpy(rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<1_000 { group.addTask { try await auth.validToken() } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(results == ["access-1"])
        #expect(await spy.callCount == 1)
    }

    @Test func manyCallersDuringLazyLoadRefreshExactlyOnce() async throws {
        // Hold the store so every caller is inside its own load at the same time.
        let store = HeldTokenStore(tokens: tokens("stored", expiresIn: 0))
        let spy = RefreshSpy(rejectsReuse: true)
        let auth = AuthCoordinator(store: store, refresher: spy.refresher, configuration: .init(clock: clock.authClock))

        let tasks = (0..<1_000).map { _ in Task { try await auth.validToken() } }
        try await store.waitForLoads(1_000)
        await store.release()

        for task in tasks {
            #expect(try await task.value(timeout: 10) == "access-1")
        }
        #expect(await spy.receivedRefreshTokens == ["refresh-stored"])
    }

    // MARK: 401 storms

    @Test func storm401WithTheCurrentTokenRefreshesExactlyOnce() async throws {
        let spy = RefreshSpy(held: true, rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a"))

        let tasks = (0..<1_000).map { _ in Task { try await auth.token(replacing: "access-a") } }
        try await waitForJoiners(auth, 999)
        await spy.release()

        for task in tasks {
            #expect(try await task.value(timeout: 10) == "access-1")
        }
        #expect(await spy.callCount == 1)
    }

    @Test func storm401WithAnAlreadyReplacedTokenCausesNoRefresh() async throws {
        let spy = RefreshSpy(rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a"))
        _ = try await auth.token(replacing: "access-a")  // refresh #1: access-a → access-1

        // 1,000 requests that were sent with access-a now report their 401s.
        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<1_000 { group.addTask { try await auth.token(replacing: "access-a") } }
            return try await group.reduce(into: Set<String>()) { $0.insert($1) }
        }
        #expect(results == ["access-1"])
        #expect(await spy.callCount == 1)  // no extra refreshes
        #expect(await auth.coalescedCount == 0)
    }

    @Test func proactiveAndReactiveCallersShareOneRefresh() async throws {
        let spy = RefreshSpy(held: true, rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        let tasks = (0..<1_000).map { i in
            Task { i.isMultiple(of: 2) ? try await auth.validToken() : try await auth.token(replacing: "access-a") }
        }
        try await waitForJoiners(auth, 999)
        await spy.release()

        for task in tasks {
            #expect(try await task.value(timeout: 10) == "access-1")
        }
        #expect(await spy.callCount == 1)
    }

    // MARK: Rotation over many rounds

    @Test func everyRoundUsesTheLatestRefreshTokenExactlyOnce() async throws {
        let spy = RefreshSpy(rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a"))
        let rounds = 50

        for round in 1...rounds {
            let token = try await auth.validToken()
            // 100 requests all get a 401 for the same token at once.
            try await withThrowingTaskGroup(of: String.self) { group in
                for _ in 0..<100 { group.addTask { try await auth.token(replacing: token) } }
                for try await result in group { #expect(result == "access-\(round)") }
            }
        }

        #expect(await spy.callCount == rounds)
        #expect(await spy.reusedRefreshTokens.isEmpty)
        #expect(await spy.receivedRefreshTokens == ["refresh-a"] + (1..<rounds).map { "refresh-\($0)" })
        #expect(try await store.load()?.refreshToken == "refresh-\(rounds)")
    }

    // MARK: Session lifecycle under load

    @Test func logoutDuringARefreshWithManyWaitersThenNewLogin() async throws {
        let spy = RefreshSpy(held: true, rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("userA", expiresIn: 0))

        let waiters = (0..<500).map { _ in Task { try await auth.validToken() } }
        try await waitForJoiners(auth, 499)

        await auth.logout()
        await auth.login(tokens("userB"))
        await spy.release()  // user A's refresh finishes late

        for waiter in waiters {
            await #expect(throws: AuthError.sessionExpired) { try await waiter.value(timeout: 10) }
        }
        #expect(try await auth.validToken() == "access-userB")
        #expect(try await store.load() == tokens("userB"))
        #expect(await spy.callCount == 1)
    }

    // MARK: Cancellation under load

    @Test func cancellingHalfTheWaitersLeavesTheRestUnaffected() async throws {
        let spy = RefreshSpy(held: true, rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("a", expiresIn: 0))

        let tasks = (0..<1_000).map { _ in Task { try await auth.validToken() } }
        try await waitForJoiners(auth, 999)

        let (cancelled, kept) = (tasks.enumerated().filter { $0.offset.isMultiple(of: 2) }.map(\.element),
                                 tasks.enumerated().filter { !$0.offset.isMultiple(of: 2) }.map(\.element))
        cancelled.forEach { $0.cancel() }  // includes the caller that started the refresh

        // Cancelled callers return while the refresh is still being held.
        for task in cancelled {
            await #expect(throws: CancellationError.self) { try await task.value(timeout: 10) }
        }
        #expect(await spy.callCount == 1)

        await spy.release()
        for task in kept {
            #expect(try await task.value(timeout: 10) == "access-1")
        }
        #expect(await spy.callCount == 1)
    }

    // MARK: Chaos

    @Test func randomMixOfOperationsNeverReusesARefreshToken() async throws {
        let spy = RefreshSpy(rejectsReuse: true)
        let auth = makeCoordinator(spy)
        await auth.login(tokens("0", expiresIn: 0))

        await withTaskGroup(of: Void.self) { group in
            for i in 0..<2_000 {
                group.addTask {
                    switch i % 10 {
                    case 0:
                        await auth.login(tokens("login-\(i)", expiresIn: 0))
                    case 1:
                        await auth.logout()
                    case 2...5:
                        _ = try? await auth.validToken()
                    default:
                        if let token = try? await auth.validToken() {
                            _ = try? await auth.token(replacing: token)
                        }
                    }
                }
            }
        }

        // With strict rotation, sending any refresh token twice would log the user out.
        #expect(await spy.reusedRefreshTokens.isEmpty)

        // Once everything settles, the store matches what the coordinator hands out.
        do {
            let token = try await auth.validToken()
            #expect(try await store.load()?.accessToken == token)
        } catch AuthError.notAuthenticated {
            #expect(try await store.load() == nil)
        }
    }
}
