/// Exchanges a refresh token for new tokens, usually by calling the token endpoint.
///
/// If the returned tokens have no refresh token, the coordinator keeps using
/// the old one (servers that don't rotate refresh tokens omit it).
public struct Refresher: Sendable {
    public var refresh: @Sendable (_ refreshToken: String) async throws -> Tokens

    public init(_ refresh: @escaping @Sendable (_ refreshToken: String) async throws -> Tokens) {
        self.refresh = refresh
    }
}
