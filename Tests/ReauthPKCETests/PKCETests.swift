import Foundation
import Testing
@testable import ReauthPKCE

@Suite struct PKCETests {
    @Test func rfc7636AppendixBTestVector() throws {
        let pkce = try #require(PKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"))
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        #expect(pkce.method == "S256")
    }

    @Test func generatedVerifiersAreValidAndUnique() throws {
        let verifiers = (0..<100).map { _ in PKCE() }
        for pkce in verifiers {
            #expect(pkce.verifier.count == 43)
            // Valid by the same rules as an app-supplied verifier, with a matching challenge.
            #expect(PKCE(verifier: pkce.verifier) == pkce)
        }
        #expect(Set(verifiers.map(\.verifier)).count == 100)
    }

    @Test(arguments: [
        String(repeating: "a", count: 42),
        String(repeating: "a", count: 129),
        String(repeating: "a", count: 42) + "+",
        String(repeating: "a", count: 42) + "=",
        String(repeating: "a", count: 42) + "é",
    ])
    func invalidVerifiersAreRejected(verifier: String) {
        #expect(PKCE(verifier: verifier) == nil)
    }

    @Test(arguments: [43, 128])
    func verifierLengthLimitsAreAccepted(length: Int) {
        #expect(PKCE(verifier: String(repeating: "a", count: length)) != nil)
    }
}

@Test func pkceVersionMatchesCore() {
    #expect(ReauthPKCE.version == "0.1.0")
}
