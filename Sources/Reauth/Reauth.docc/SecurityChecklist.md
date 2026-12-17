# Security Checklist

What Reauth does to protect tokens, and what's left to your app.

## What Reauth does

- **Host allowlist.** ``AuthenticatedSession`` requires `authorizedHosts` and
  sends the token only to those hosts (exact, case-insensitive match, no
  wildcards). Requests to any other host are sent without it.
- **HTTPS only.** The token is never added to a plain `http://` request.
- **Redirects.** If a redirect leaves the allowlist, the token header is
  removed before the redirected request is sent.
- **No tokens in URLs.** The access token only ever travels in a header, and
  the refresh token only in the body of a POST to the token endpoint.
- **The refresh token never reaches the resource server.** Only the
  ``Refresher`` sees it, and it's sent only to `tokenURL`.
- **Redaction.** ``Tokens`` prints, debug-prints and `dump`s with tokens
  masked (`•••` plus the last 4 characters of long tokens). Messages sent to
  the ``AuthConfiguration/log`` hook are redacted the same way.
- **Keychain.** ``KeychainTokenStore`` uses
  `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`: available to background
  refreshes after the first unlock, never synced to iCloud or restored to
  another device.
- **Rotation-safe.** A new refresh token is saved before the refresh finishes,
  and a refresh token is never sent twice.
- **No caching.** Token requests ignore `URLCache`.
- **PKCE.** `ReauthPKCE` uses `S256` only, a 256-bit verifier from
  `SecRandomCopyBytes`, a random `state` checked before anything else in the
  redirect, and the system browser sheet, never an embedded web view (RFC 8252).

## What your app should do

- **List only your own API hosts** in `authorizedHosts`. Never add a
  third-party or CDN host.
- **Use `authorized: false`** for endpoints that must not see the token.
- **Share the Keychain item deliberately.** Set `accessGroup` only when an app
  extension needs the tokens. Reauth doesn't yet coordinate refreshes *across
  processes*, so with strict rotation, let only one process refresh.
- **Don't log tokens yourself.** Print ``Tokens`` (redacted), never
  `tokens.accessToken`.
- **Validate ID tokens** if you use OpenID Connect. Reauth sends a `nonce` but
  doesn't check ID token signatures or claims.
- **Consider certificate pinning** for the token endpoint if your threat model
  needs it, through the `URLSession` you pass in.
