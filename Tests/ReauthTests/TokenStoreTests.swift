import Foundation
import Testing
import Reauth

@Suite struct InMemoryTokenStoreTests {
    @Test func saveLoadClear() async throws {
        let store: any TokenStore = InMemoryTokenStore()
        #expect(try await store.load() == nil)

        let tokens = Tokens(accessToken: "a", refreshToken: "r", expiresAt: nil)
        try await store.save(tokens)
        #expect(try await store.load() == tokens)

        try await store.clear()
        #expect(try await store.load() == nil)
    }
}

@Suite struct KeychainTokenStoreTests {
    /// A unique service per test so parallel tests don't share an item.
    /// `swift test` is unsigned, so it can't use the data protection keychain on macOS.
    let store = KeychainTokenStore(
        service: "dev.reauth.tests.\(UUID().uuidString)",
        usesDataProtectionKeychain: false
    )

    @Test func saveLoadOverwriteClear() async throws {
        #expect(try await store.load() == nil)

        let first = Tokens(accessToken: "a1", refreshToken: "r1", expiresAt: Date(timeIntervalSince1970: 100))
        try await store.save(first)
        #expect(try await store.load() == first)

        // A rotated refresh token must replace the old one, not add a second item.
        let rotated = Tokens(accessToken: "a2", refreshToken: "r2", expiresAt: nil)
        try await store.save(rotated)
        #expect(try await store.load() == rotated)

        try await store.clear()
        #expect(try await store.load() == nil)
    }

    @Test func clearingAnEmptyStoreSucceeds() async throws {
        try await store.clear()
    }
}
