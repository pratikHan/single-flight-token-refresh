#if os(iOS) || os(macOS) || os(visionOS)
import AuthenticationServices
import Reauth

extension PKCEFlow {
    /// Logs in through the system browser sheet (`ASWebAuthenticationSession`)
    /// and returns the tokens, ready for `AuthCoordinator.login(_:)`.
    ///
    /// - Parameters:
    ///   - configuration: the server, client and redirect to use.
    ///   - prefersEphemeralSession: don't share cookies with Safari, so the
    ///     user isn't silently signed in again and no consent alert is shown.
    ///   - anchor: the window to show the sheet over. Defaults to the key window.
    /// - Throws: ``PKCEError/cancelled`` if the user closes the sheet or the
    ///   task is cancelled; see ``tokens(fromCallback:)`` for the rest.
    @MainActor
    public static func authorize(
        _ configuration: Configuration,
        prefersEphemeralSession: Bool = false,
        anchor: ASPresentationAnchor? = nil
    ) async throws -> Tokens {
        try await authorize(configuration) { url in
            try await WebAuthenticationSession(ephemeral: prefersEphemeralSession, anchor: anchor)
                .open(url, redirectURI: configuration.redirectURI)
        }
    }
}

/// Wraps the completion-handler API in `async`, and cancels the sheet when
/// the calling task is cancelled.
@MainActor
private final class WebAuthenticationSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private let ephemeral: Bool
    private let anchor: ASPresentationAnchor?
    private var session: ASWebAuthenticationSession?

    init(ephemeral: Bool, anchor: ASPresentationAnchor?) {
        self.ephemeral = ephemeral
        self.anchor = anchor
    }

    func open(_ url: URL, redirectURI: URL) async throws -> URL {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let completion = { @Sendable (callbackURL: URL?, error: Error?) in
                    if let callbackURL {
                        continuation.resume(returning: callbackURL)
                    } else if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin {
                        continuation.resume(throwing: PKCEError.cancelled)
                    } else {
                        continuation.resume(throwing: error ?? PKCEError.couldNotStart)
                    }
                }
                guard !Task.isCancelled, let session = makeSession(url, redirectURI, completion) else {
                    continuation.resume(throwing: Task.isCancelled ? PKCEError.cancelled : PKCEError.couldNotStart)
                    return
                }
                session.presentationContextProvider = self
                session.prefersEphemeralWebBrowserSession = ephemeral
                self.session = session
                // When `start()` fails the completion handler is never called.
                if !session.start() { continuation.resume(throwing: PKCEError.couldNotStart) }
            }
        } onCancel: {
            Task { @MainActor in self.session?.cancel() }
        }
    }

    private func makeSession(
        _ url: URL, _ redirectURI: URL, _ completion: @escaping @Sendable (URL?, Error?) -> Void
    ) -> ASWebAuthenticationSession? {
        guard let scheme = redirectURI.scheme?.lowercased() else { return nil }
        guard scheme == "https" else {
            return ASWebAuthenticationSession(url: url, callbackURLScheme: scheme, completionHandler: completion)
        }
        // Universal-link redirects need the newer callback API.
        guard #available(iOS 17.4, macOS 14.4, visionOS 1.1, *), let host = redirectURI.host else { return nil }
        return ASWebAuthenticationSession(url: url, callback: .https(host: host, path: redirectURI.path), completionHandler: completion)
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if let anchor { return anchor }
        #if os(macOS)
        return NSApplication.shared.keyWindow ?? ASPresentationAnchor()
        #else
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows)
        return windows.first(where: \.isKeyWindow) ?? ASPresentationAnchor()
        #endif
    }
}
#endif
