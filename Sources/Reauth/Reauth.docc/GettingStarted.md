# Getting Started

Set up a coordinator, send requests through it, and react when the session ends.

## Create the coordinator

Create one ``AuthCoordinator`` for the whole app, and keep it for the app's
lifetime. It owns the tokens: it loads them from the store the first time
they are needed, saves every refreshed pair, and clears them on logout.

```swift
import Reauth

let auth = AuthCoordinator(
    store: KeychainTokenStore(service: "com.example.auth"),
    refresher: .oauth2(
        tokenURL: URL(string: "https://auth.example.com/oauth/token")!,
        clientID: "ios-app"
    )
)
```

``Refresher/oauth2(tokenURL:clientID:scopes:additionalParameters:session:clock:)``
implements the standard OAuth 2.0 refresh grant. For any other server, write
your own ``Refresher``. Throw ``TokenEndpointError`` for error responses, so
``FailureClassifier/default`` can tell a revoked session from a network blip:

```swift
let refresher = Refresher { refreshToken in
    let response = try await myAPI.refresh(refreshToken)
    return Tokens(accessToken: response.access, refreshToken: response.refresh,
                  expiresIn: response.ttl, receivedAt: Date())
}
```

## Log in

After the user signs in, hand the tokens to the coordinator. The optional
`ReauthPKCE` product does the browser sign-in for you:

```swift
import ReauthPKCE

let tokens = try await PKCEFlow.authorize(.init(
    authorizeURL: URL(string: "https://auth.example.com/authorize")!,
    tokenURL: URL(string: "https://auth.example.com/oauth/token")!,
    clientID: "ios-app",
    redirectURI: URL(string: "com.example.app:/oauth/callback")!,
    scopes: ["openid", "profile", "offline_access"]
))
await auth.login(tokens)
```

## Send requests

``AuthenticatedSession`` wraps `URLSession`. It adds the token to requests for
the hosts you list, and after a `401` it refreshes and retries once.

```swift
let api = AuthenticatedSession(coordinator: auth, authorizedHosts: ["api.example.com"])

let (data, response) = try await api.data(for: URLRequest(url: profileURL))
```

Pass `authorized: false` for public endpoints. To use another networking
library, call the coordinator directly:

```swift
var request = URLRequest(url: profileURL)
let token = try await auth.validToken()
request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
// … if the server answers 401:
let fresh = try await auth.token(replacing: token)
// retry once with `fresh`; if that is rejected too, stop.
```

## React when the session ends

``AuthCoordinator/events()`` emits ``AuthEvent/sessionExpired`` **once** when
the refresh token stops working, however many requests were waiting:

```swift
Task {
    for await event in await auth.events() where event == .sessionExpired {
        router.showLogin()
    }
}
```

Requests that were waiting throw ``AuthError/sessionExpired``. Afterwards,
requests fail immediately with ``AuthError/notAuthenticated`` and no network
call, until the next ``AuthCoordinator/login(_:)``.

## Tune the behaviour

``AuthConfiguration`` sets how early tokens are refreshed (`leeway`, 60 s by
default), a timeout for the refresh call, optional retries for transient
failures, and a logging hook that only ever sees redacted tokens:

```swift
let auth = AuthCoordinator(store: store, refresher: refresher, configuration: .init(
    leeway: 120,
    refreshTimeout: 15,
    transientRetries: 2,
    log: { print("[auth]", $0) }
))
```
