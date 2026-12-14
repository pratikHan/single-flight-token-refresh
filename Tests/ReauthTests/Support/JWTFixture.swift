import Foundation

/// Builds an unsigned JWT with the given payload, for tests only.
func makeJWT(payload: String) -> String {
    func base64URL(_ string: String) -> String {
        Data(string.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
    return [base64URL(#"{"alg":"none"}"#), base64URL(payload), "signature"].joined(separator: ".")
}
