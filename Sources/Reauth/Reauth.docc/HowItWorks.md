# How It Works

A walkthrough of the concurrency design: one refresh for many callers, actor
reentrancy, cancellation, and sessions.

## The problem

An app sends ten requests when a screen opens. The access token expired a
second ago, so all ten get a `401`. A naive client then sends ten refresh
requests. With **refresh-token rotation**, the first one succeeds and
invalidates the refresh token. The other nine present a token that's already
been used, the server treats that as theft, and the user is logged out.

The fix is a *single flight*: however many callers need a refresh at once,
only one runs, and everyone shares its result.

## One actor, one state

``AuthCoordinator`` is an actor, so only one piece of code runs inside it at a
time. Its whole state is one enum:

```swift
private enum State {
    case unloaded                                         // store not read yet
    case unauthenticated
    case authenticated(Tokens, session: UInt64)
    case refreshing(Task<Tokens, Error>, session: UInt64)
}
```

While a refresh runs, the state **holds the refresh task**. A caller that finds
`.refreshing(task, …)` doesn't start anything; it awaits that same task.

```
 Request A ─┐                        ┌─► retry A ✓
 Request B ─┼─► 401 ─► coordinator ──┼─► retry B ✓
 Request C ─┘   (same old token)     └─► retry C ✓
                     │
                     └─ starts ONE Task ─► POST /token ─► save tokens ─► resume all waiters
```

```
 caller A          caller B          AuthCoordinator (actor)              token endpoint
    │ validToken()    │                    │                                    │
    │────────────────────────────────────►│ state = .authenticated(expired)     │
    │                 │                    │ task = Task { refresh }            │
    │                 │                    │ state = .refreshing(task)  ◄─ no await in between
    │  await task ◄───────────────────────│────────── POST /token ───────────►│
    │                 │ validToken()       │                                    │
    │                 │──────────────────►│ state is .refreshing(task)          │
    │                 │  await task ◄─────│ (coalescedCount += 1)               │
    │                 │                    │◄───────────── new tokens ──────────│
    │                 │                    │ store.save(new)  ◄─ before anyone wakes
    │                 │                    │ state = .authenticated(new)        │
    │◄──── token ─────│◄──── token ────────│                                    │
```

## The reentrancy trap

Actors prevent data races, but **not** logic races. While an actor method is
suspended at an `await`, other calls can run inside the same actor. When the
method resumes, the state may have changed under it.

This version looks correct, and it is wrong:

```swift
// ❌ Broken
func validToken() async throws -> String {
    if case .authenticated(let tokens, _) = state, tokens.isExpired {
        let fresh = try await refresher.refresh(tokens.refreshToken)  // suspends here…
        state = .authenticated(fresh, …)                              // …others ran meanwhile
        return fresh.accessToken
    }
    …
}
```

Ten callers each pass the `if` before any of them reaches the assignment, so
ten refreshes start. Reauth follows two rules everywhere:

1. **No `await` between reading the state and changing it.** The refresh task
   is created and stored in `state` synchronously, and only *then* awaited. By
   the time any other caller runs, it sees `.refreshing`.
2. **Check the state again after every `await`.** When the refresh returns, it
   checks that the state is still *its own* `.refreshing` for *its own*
   session before writing anything. If a logout or a new login happened
   meanwhile, the result is thrown away.

The same rule applies to the first load from the store: two callers can both
start loading, and the one that finishes second must not overwrite what the
first one (or a logout) decided.

## Sessions

Every ``AuthCoordinator/login(_:)`` starts a new session with a new number.
Each refresh remembers the session it belongs to. Picture this sequence:

1. A refresh starts for session 1.
2. The user logs out, then logs in as someone else (session 2).
3. The slow refresh from step 1 finally returns tokens for the **old** user.

Without session numbers, step 3 would replace the new user's tokens with the
old user's. With them, the refresh sees the state is no longer
`.refreshing(_, session: 1)` and drops its result. Its waiters get
``AuthError/sessionExpired``.

## Cancellation isolation

The refresh is an **unstructured** `Task`, not a child of any caller. So when
the view that started it disappears and its task is cancelled, the refresh
keeps going for everyone else.

But a cancelled caller should stop *waiting*. `await task.value` ignores the
caller's cancellation, and cancelling `task` would cancel everyone. So each
caller waits through its own `AsyncThrowingStream`, which ends as soon as
*that* caller is cancelled. The shared task is never touched.

## Rotation-safe saving

When the refresh returns, the new tokens are saved to the store **before** any
waiter wakes up. If the app is killed a moment later, the store already holds
the new refresh token, never the one the server just invalidated.

Store writes are also queued one behind another, in the order the actor
decided them. A slow save from a refresh can never land after the clear from a
later logout.

## Reactive refresh: which token failed?

When a request gets a `401`, ``AuthenticatedSession`` doesn't just ask for "a
new token". It calls ``AuthCoordinator/token(replacing:)`` with the token that
**failed**:

- If the coordinator's current token is **different**, someone already
  refreshed. The new token is returned at once, with no network call.
- If it's the **same**, a refresh is started (or joined).

So a storm of fifty `401`s from the same old token causes exactly one refresh.
A request is retried **at most once**: if the fresh token is rejected too, the
request fails with ``AuthError/unauthorized`` instead of looping.

## Transient or terminal

A failed refresh means one of two very different things:

| Kind | Examples | What happens |
|------|----------|--------------|
| **Terminal** | `invalid_grant`, `invalid_client`, 400, 401 from the token endpoint | Store cleared, waiters get ``AuthError/sessionExpired``, **one** ``AuthEvent/sessionExpired`` event, state becomes `.unauthenticated` |
| **Transient** | offline, timeout, 5xx, a captive portal's HTML | Every waiter gets the error, the tokens are **kept**, the next call tries again |

When in doubt, Reauth treats the error as transient: logging someone out by
mistake is worse than one failed request. ``FailureClassifier`` can change
this.

## Where to read the code

The whole design is in `AuthCoordinator.swift`. Every `await` inside the actor
is followed by a comment that starts with "Reentrancy check:".
