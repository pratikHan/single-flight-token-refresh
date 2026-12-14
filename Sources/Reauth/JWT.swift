import Foundation

/// Reads claims from a JWT **without verifying it**. Only used to guess the
/// expiry when the token response has no `expires_in`.
enum JWT {
    private struct Claims: Decodable {
        let exp: Double?
    }

    static func expirationDate(of token: String) -> Date? {
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3,
              let payload = base64URLDecode(parts[1]),
              let exp = try? JSONDecoder().decode(Claims.self, from: payload).exp
        else { return nil }
        return Date(timeIntervalSince1970: exp)
    }

    static func base64URLDecode(_ string: Substring) -> Data? {
        var base64 = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        return Data(base64Encoded: base64)
    }
}
