# Reauth

Single-flight token refresh for `URLSession`, built on Swift concurrency.

> 🚧 **Work in progress** — not ready for production use yet.

When many requests hit an expired token at once, Reauth makes exactly **one** refresh call. Every other caller waits for it, then each request is retried once. If the session is truly invalid, the user is logged out cleanly and only once. It's safe with refresh-token rotation.

## Planned features

- Actor-based coordinator: one refresh in flight, with all callers awaiting the same task
- Proactive refresh before expiry, plus reactive refresh on `401`, with a single retry (no loops)
- Distinguishes transient from terminal failures, so a network blip never logs the user out
- Session generations, so a late refresh from an old session can't overwrite a new login
- `URLSession` wrapper with a host allowlist, so tokens never leak to third-party hosts
- Keychain token store (with app-extension sharing)
- Optional PKCE helper: verifier/challenge, `state` validation, async `ASWebAuthenticationSession`
- Swift 6 strict concurrency, zero dependencies

## Installation

Coming soon (Swift Package Manager).

## License

MIT
