import Reauth

/// An in-memory store whose `load()` calls pause until the test releases them,
/// so tests can make many loads overlap or change the session mid-load.
actor HeldTokenStore: TokenStore {
    private var tokens: Tokens?
    private var held: [CheckedContinuation<Void, Never>] = []
    private var isHeld = true
    private(set) var loadCount = 0

    init(tokens: Tokens?) {
        self.tokens = tokens
    }

    func load() async -> Tokens? {
        loadCount += 1
        let loaded = tokens  // read now, as a real store would, before the pause
        if isHeld {
            await withCheckedContinuation { held.append($0) }
        }
        return loaded
    }

    func save(_ tokens: Tokens) { self.tokens = tokens }
    func clear() { tokens = nil }

    func release() {
        isHeld = false
        held.forEach { $0.resume() }
        held.removeAll()
    }

    nonisolated func waitForLoads(_ count: Int) async throws {
        try await waitUntil { await self.loadCount >= count }
    }
}
