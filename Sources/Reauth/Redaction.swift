/// Hides secrets in logs and descriptions.
enum Redaction {
    /// Shows only the last 4 characters of secrets that are long enough for
    /// that to be safe; shorter secrets are hidden completely.
    static func redact(_ secret: String) -> String {
        secret.count >= 16 ? "•••" + secret.suffix(4) : "•••"
    }
}
