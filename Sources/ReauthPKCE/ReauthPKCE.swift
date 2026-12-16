import Reauth

/// ReauthPKCE: an optional helper for the initial OAuth 2.0 login using
/// PKCE (RFC 7636) and `ASWebAuthenticationSession` (RFC 8252).
///
/// Start with ``PKCEFlow/authorize(_:prefersEphemeralSession:anchor:)``,
/// then pass the tokens to `AuthCoordinator.login(_:)`.
public enum ReauthPKCE {
    /// Matches the core library version; both products are released together.
    public static let version = Reauth.version
}
