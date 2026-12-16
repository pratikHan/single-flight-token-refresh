import CryptoKit
import Foundation
import Security

/// A PKCE code verifier and its `S256` code challenge (RFC 7636).
///
/// The verifier stays in the app; only the challenge goes to the browser. The
/// token endpoint then checks that whoever exchanges the code knows the
/// verifier, so an app that intercepts the redirect can't use the code.
public struct PKCE: Sendable, Equatable {
    public let verifier: String
    public let challenge: String
    /// Always `S256`; the weaker `plain` method isn't supported.
    public var method: String { "S256" }

    /// A new random verifier of 43 characters (32 random bytes).
    public init() {
        self.init(uncheckedVerifier: randomURLSafeString(byteCount: 32))
    }

    /// Uses an existing verifier. Returns `nil` unless it has 43–128
    /// characters, all `A–Z a–z 0–9 - . _ ~`.
    public init?(verifier: String) {
        let allowed = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        guard (43...128).contains(verifier.count), verifier.allSatisfy(allowed.contains) else { return nil }
        self.init(uncheckedVerifier: verifier)
    }

    private init(uncheckedVerifier verifier: String) {
        self.verifier = verifier
        challenge = base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }
}

/// `byteCount` bytes from the system's secure random generator, base64url-encoded.
func randomURLSafeString(byteCount: Int) -> String {
    var bytes = [UInt8](repeating: 0, count: byteCount)
    let status = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
    precondition(status == errSecSuccess, "SecRandomCopyBytes failed: \(status)")
    return base64URL(Data(bytes))
}

/// Base64url without padding (RFC 4648 §5).
func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
        .replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
        .replacingOccurrences(of: "=", with: "")
}
