import Testing
@testable import ReauthPKCE

@Test func pkceVersionMatchesCore() {
    #expect(ReauthPKCE.version == "0.0.0")
}
