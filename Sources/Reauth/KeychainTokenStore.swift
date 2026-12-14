import Foundation
import Security

/// Stores tokens in the Keychain as a single generic-password item.
///
/// Items use `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, so background
/// refreshes work while the device is locked and tokens never move to another
/// device through backups. Pass an `accessGroup` to share tokens with app
/// extensions.
public struct KeychainTokenStore: TokenStore {
    public let service: String
    public let account: String
    public let accessGroup: String?
    /// macOS only: use the iOS-style data protection keychain (the default).
    /// It requires a signed app with a keychain entitlement, so unsigned
    /// processes such as `swift test` must pass `false`. Ignored on other platforms.
    public let usesDataProtectionKeychain: Bool

    public init(
        service: String,
        account: String = "tokens",
        accessGroup: String? = nil,
        usesDataProtectionKeychain: Bool = true
    ) {
        self.service = service
        self.account = account
        self.accessGroup = accessGroup
        self.usesDataProtectionKeychain = usesDataProtectionKeychain
    }

    public func load() async throws -> Tokens? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else {
            throw KeychainError(status: status)
        }
        return try JSONDecoder().decode(Tokens.self, from: data)
    }

    public func save(_ tokens: Tokens) async throws {
        let attributes: [String: Any] = [
            kSecValueData as String: try JSONEncoder().encode(tokens),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        var status = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(baseQuery.merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw KeychainError(status: status) }
    }

    public func clear() async throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private var baseQuery: [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            // On macOS, use the iOS-style keychain so accessibility and access groups apply.
            kSecUseDataProtectionKeychain as String: usesDataProtectionKeychain,
        ]
        if let accessGroup {
            query[kSecAttrAccessGroup as String] = accessGroup
        }
        return query
    }
}

/// A Keychain call failed with `status`.
public struct KeychainError: Error, Equatable, CustomStringConvertible {
    public let status: OSStatus

    public var description: String {
        let message = SecCopyErrorMessageString(status, nil) as String? ?? "Unknown error"
        return "KeychainError(\(status)): \(message)"
    }
}
