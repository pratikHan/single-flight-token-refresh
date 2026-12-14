/// Persists tokens between app launches.
///
/// Implementations must be safe to call from any task. The coordinator saves
/// a rotated refresh token before anyone can use it, so `save` must not
/// return until the tokens are stored.
public protocol TokenStore: Sendable {
    func load() async throws -> Tokens?
    func save(_ tokens: Tokens) async throws
    func clear() async throws
}

/// Keeps tokens in memory only. Useful for tests and SwiftUI previews.
public actor InMemoryTokenStore: TokenStore {
    private var tokens: Tokens?

    public init(tokens: Tokens? = nil) {
        self.tokens = tokens
    }

    public func load() -> Tokens? { tokens }
    public func save(_ tokens: Tokens) { self.tokens = tokens }
    public func clear() { tokens = nil }
}
