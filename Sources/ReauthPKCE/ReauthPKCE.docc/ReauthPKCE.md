# ``ReauthPKCE``

The first login: OAuth 2.0 authorization code with PKCE, in the system browser sheet.

## Overview

PKCE (RFC 7636) lets an app that can't keep a client secret log in safely.
Each attempt makes a random verifier and sends only its SHA-256 hash to the
browser. An app that intercepts the redirect gets a code it can't redeem,
because the verifier never left your app.

```swift
import Reauth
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

``PKCEFlow/authorize(_:prefersEphemeralSession:anchor:)`` is available on iOS,
macOS and visionOS. If the user closes the sheet, it throws
``PKCEError/cancelled``, so you can stay on the login screen without an alert.

To drive the browser yourself, or on other platforms, use a ``PKCEFlow``
value: open ``PKCEFlow/authorizationURL``, then pass the redirect URL to
``PKCEFlow/tokens(fromCallback:)``. It checks the redirect URI and `state`
before any network call.

## Topics

### Logging in

- ``PKCEFlow``
- ``PKCEError``

### Building blocks

- ``PKCE``
