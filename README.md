# Reauth

[![CI](https://github.com/pratikHan/single-flight-token-refresh/actions/workflows/ci.yml/badge.svg)](https://github.com/pratikHan/single-flight-token-refresh/actions/workflows/ci.yml)
![Swift 6](https://img.shields.io/badge/Swift-6-orange)
![Platforms](https://img.shields.io/badge/platforms-iOS%2015%20·%20macOS%2012%20·%20tvOS%2015%20·%20watchOS%208%20·%20visionOS%201-blue)
![License: MIT](https://img.shields.io/badge/license-MIT-green)

Single-flight token refresh for `URLSession`, built on Swift concurrency.

When many requests hit an expired token at once, Reauth makes exactly **one** refresh call. Every other caller waits for it, then each request is retried once. If the session is really over, the user is logged out cleanly and only once. It's safe with refresh-token rotation.

## Features

- **One refresh, however many callers.** An actor holds the in-flight refresh task, and every caller awaits the same one.
- **Proactive and reactive.** Tokens are refreshed shortly before they expire, and after a `401` the request is retried once, with no loops.
- **Transient vs terminal.** A network blip or a `5xx` never logs the user out; `invalid_grant` does, once.
- **Session-safe.** A slow refresh from before a logout can never overwrite a new login.
- **Cancellation-safe.** Cancelling one request never cancels the refresh the others are waiting for.
- **Rotation-safe.** The new refresh token is saved before anyone uses the new access token.
- **No token leaks.** A required host allowlist, HTTPS only, the header removed on redirects to other hosts, and tokens redacted in every log.
- **Batteries included.** An OAuth 2.0 refresh grant, a Keychain store, an event stream, and an optional PKCE login with `ASWebAuthenticationSession`.
- Swift 6 strict concurrency, no locks, zero dependencies.

## Installation

Add the package in Xcode (**File › Add Package Dependencies…**) or in `Package.swift`:

```swift
.package(url: "https://github.com/pratikHan/single-flight-token-refresh.git", from: "0.1.0")
```

Then add `Reauth` to your target, and `ReauthPKCE` if you want the browser login.

## Quick start

```swift
import Reauth

// 1. One coordinator for the whole app.
let auth = AuthCoordinator(
    store: KeychainTokenStore(service: "com.example.auth"),
    refresher: .oauth2(tokenURL: URL(string: "https://auth.example.com/oauth/token")!, clientID: "ios-app")
)

// 2. Send requests through it. The token is added only for these hosts.
let api = AuthenticatedSession(coordinator: auth, authorizedHosts: ["api.example.com"])
let (data, response) = try await api.data(for: URLRequest(url: profileURL))

// 3. Show the login screen once when the session ends.
for await event in await auth.events() where event == .sessionExpired {
    router.showLogin()
}
```

Log in with PKCE (`import ReauthPKCE`, iOS, macOS and visionOS):

```swift
let tokens = try await PKCEFlow.authorize(.init(
    authorizeURL: URL(string: "https://auth.example.com/authorize")!,
    tokenURL: URL(string: "https://auth.example.com/oauth/token")!,
    clientID: "ios-app",
    redirectURI: URL(string: "com.example.app:/oauth/callback")!,
    scopes: ["openid", "profile", "offline_access"]
))
await auth.login(tokens)
```

Using another networking library? Call the coordinator yourself:

```swift
let token = try await auth.validToken()                // refreshed first if about to expire
// … the server says 401:
let fresh = try await auth.token(replacing: token)     // refreshes only if nobody else has
```

## How it works

```mermaid
sequenceDiagram
    participant A as Request A
    participant B as Request B
    participant C as AuthCoordinator (actor)
    participant S as Token endpoint
    A->>C: validToken()
    Note over C: token expired → state = .refreshing(task)<br/>(no await in between)
    C->>S: POST /token (once)
    B->>C: validToken()
    Note over C: already .refreshing → B awaits the same task
    S-->>C: new tokens
    Note over C: still the same session? save to Keychain first
    C-->>A: new access token
    C-->>B: new access token
```

The interesting part is **actor reentrancy**. While an actor method waits at an `await`, other calls run inside the same actor. So Reauth never awaits between checking the state and changing it, and it checks the state again after every `await`. The full walkthrough covers reentrancy, session numbers, cancellation and rotation: [`HowItWorks.md`](Sources/Reauth/Reauth.docc/HowItWorks.md). To read it with the rest of the API docs, open the package in Xcode and choose **Product › Build Documentation**.

## Demo app

[`Examples/ReauthDemo.swiftpm`](Examples/ReauthDemo.swiftpm) is a SwiftUI app with a fake server built in. Open it in Xcode, run it, tap **Log in**, then:

1. **Server rejects the access token** → **Fire 50 requests**: 50 requests get a `401`, the server sees **one** refresh, and all 50 succeed on retry.
2. **Server fails the next refresh (503)** → fire: the requests fail, but you stay logged in.
3. **Server revokes the refresh token** → fire: you're logged out, with exactly one `sessionExpired` event.

The counters show refreshes performed against callers that joined a refresh, and the log shows the redacted tokens.

## Security

The token only goes to `authorizedHosts`, only over HTTPS, and never into URLs or logs. The refresh token is only ever sent to the token endpoint. Tokens are stored with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. See the [security checklist](Sources/Reauth/Reauth.docc/SecurityChecklist.md) for what Reauth handles and what your app should do.

## Testing

```sh
swift test --sanitize=thread
```

There are 100+ tests, all run under Thread Sanitizer in CI. They include 1,000 concurrent callers making exactly one refresh, `401` storms, logout and login during a refresh, cancellation of a waiting caller, transient vs terminal failures, and the RFC 7636 PKCE test vector. A virtual clock makes expiry and timeouts deterministic, and a `URLProtocol` stub runs the real `URLSession` code paths.

## Requirements

- Swift 6.0+ (Xcode 16+)
- iOS 15, macOS 12, tvOS 15, watchOS 8, visionOS 1
- `PKCEFlow.authorize` (the browser sheet): iOS, macOS and visionOS. `https` redirects need iOS 17.4 / macOS 14.4.

## Limitations

- Several **processes** (an app and its extensions) sharing one Keychain item don't coordinate refreshes yet. With strict rotation, let only one of them refresh.
- No ID token validation, OIDC discovery or DPoP. Reauth sends a `nonce` for OIDC but doesn't check it.

## License

MIT. See [LICENSE](LICENSE).
