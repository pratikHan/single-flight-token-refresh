# ``Reauth``

Single-flight token refresh for `URLSession`, built on Swift concurrency.

## Overview

When many requests find an expired or rejected access token at the same time,
Reauth makes exactly **one** refresh call. Every other caller waits for it,
then each request is retried once. If the session is really over, the user is
logged out cleanly and only once. It's safe with refresh-token rotation.

```swift
let auth = AuthCoordinator(
    store: KeychainTokenStore(service: "com.example.auth"),
    refresher: .oauth2(tokenURL: tokenURL, clientID: "ios-app")
)
let api = AuthenticatedSession(coordinator: auth, authorizedHosts: ["api.example.com"])

let (data, response) = try await api.data(for: URLRequest(url: profileURL))
```

## Topics

### Essentials

- <doc:GettingStarted>
- <doc:HowItWorks>
- <doc:SecurityChecklist>

### Coordinating tokens

- ``AuthCoordinator``
- ``AuthConfiguration``
- ``AuthError``
- ``AuthEvent``
- ``AuthClock``

### Making requests

- ``AuthenticatedSession``
- ``UnauthorizedRule``

### Refreshing

- ``Refresher``
- ``FailureClassifier``
- ``RefreshFailureKind``
- ``TokenEndpointError``

### Storing tokens

- ``Tokens``
- ``TokenStore``
- ``KeychainTokenStore``
- ``KeychainError``
- ``InMemoryTokenStore``
