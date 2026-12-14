import Reauth

/// ReauthPKCE: an optional helper for the initial OAuth 2.0 login using
/// PKCE (RFC 7636) and `ASWebAuthenticationSession` (RFC 8252).
///
/// The API (`PKCEFlow`, verifier/challenge generation, URL builders) is
/// added in a later build step.
public enum ReauthPKCE {
    /// Matches the core library version; both products are released together.
    public static let version = Reauth.version
}
