# Changelog

All notable changes to this project are documented here. The project follows
[Semantic Versioning](https://semver.org). Until 1.0, minor versions may
include breaking changes.

## [0.1.0] - 2026-12-16

First release.

### Reauth
- `AuthCoordinator` actor: single-flight refresh, proactive refresh with a
  leeway, `token(replacing:)` for reactive refresh, session numbers, cancellation
  isolation, rotation-safe saving, and lazy loading from the store.
- Failure handling: `FailureClassifier` (transient vs terminal), a refresh
  timeout, optional retries with backoff, logout with a single
  `sessionExpired` event.
- `AuthenticatedSession`: `data`, `upload` and `download` with a required host
  allowlist, HTTPS only, the token removed on redirects that leave the allowlist,
  a per-request opt-out, and one retry after a rejected token (`UnauthorizedRule`).
- `Refresher.oauth2`: the OAuth 2.0 `refresh_token` grant.
- `Tokens` with redacted descriptions, `expires_in` and JWT `exp` expiry.
- `KeychainTokenStore` and `InMemoryTokenStore`.
- `events()` stream, a redacting log hook, and refresh/coalescing counters.

### ReauthPKCE
- `PKCE` verifier and `S256` challenge.
- `PKCEFlow`: authorization URL and token request builders, redirect and
  `state` checks, `nonce` for OpenID Connect.
- `PKCEFlow.authorize`: async `ASWebAuthenticationSession` on iOS, macOS and
  visionOS.

### Also
- DocC catalog with a getting-started guide, a "how it works" concurrency
  walkthrough and a security checklist.
- Demo app (`Examples/ReauthDemo.swiftpm`).

[0.1.0]: https://github.com/pratikHan/single-flight-token-refresh/releases/tag/v0.1.0
