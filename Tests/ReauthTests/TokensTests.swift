import Foundation
import Testing
@testable import Reauth

@Suite struct TokensTests {
    let start = Date(timeIntervalSince1970: 1_000_000)

    @Test func expiresInBecomesAbsoluteDate() {
        let tokens = Tokens(accessToken: "a", refreshToken: "r", expiresIn: 3600, receivedAt: start)
        #expect(tokens.expiresAt == start.addingTimeInterval(3600))
    }

    @Test func expiresInWinsOverJWTClaim() {
        let jwt = makeJWT(payload: #"{"exp":5}"#)
        let tokens = Tokens(accessToken: jwt, refreshToken: nil, expiresIn: 60, receivedAt: start)
        #expect(tokens.expiresAt == start.addingTimeInterval(60))
    }

    @Test func fallsBackToJWTExpClaim() {
        let jwt = makeJWT(payload: #"{"sub":"user","exp":2000000}"#)
        let tokens = Tokens(accessToken: jwt, refreshToken: nil, expiresIn: nil, receivedAt: start)
        #expect(tokens.expiresAt == Date(timeIntervalSince1970: 2_000_000))
    }

    @Test func unknownExpiryWhenNotAJWT() {
        let tokens = Tokens(accessToken: "opaque-token", refreshToken: nil, expiresIn: nil, receivedAt: start)
        #expect(tokens.expiresAt == nil)
    }

    @Test(arguments: [
        (secondsUntilExpiry: 3600.0, leeway: 60.0, expected: false),
        (secondsUntilExpiry: 61, leeway: 60, expected: false),
        (secondsUntilExpiry: 60, leeway: 60, expected: true),   // exactly at the leeway boundary
        (secondsUntilExpiry: 10, leeway: 60, expected: true),   // inside leeway
        (secondsUntilExpiry: -10, leeway: 60, expected: true),  // already expired
        (secondsUntilExpiry: 10, leeway: 0, expected: false),
    ])
    func needsRefresh(secondsUntilExpiry: TimeInterval, leeway: TimeInterval, expected: Bool) {
        let tokens = Tokens(accessToken: "a", refreshToken: "r", expiresAt: start.addingTimeInterval(secondsUntilExpiry))
        #expect(tokens.needsRefresh(at: start, leeway: leeway) == expected)
    }

    @Test func unknownExpiryNeverNeedsRefresh() {
        let tokens = Tokens(accessToken: "a", refreshToken: "r", expiresAt: nil)
        #expect(!tokens.needsRefresh(at: .distantFuture, leeway: 60))
    }

    @Test func injectedClockDrivesExpiry() {
        let clock = ManualClock(start)
        let config = AuthConfiguration(clock: clock.authClock)
        let tokens = Tokens(accessToken: "a", refreshToken: "r", expiresIn: 300, receivedAt: config.clock.now())

        #expect(!tokens.needsRefresh(at: config.clock.now(), leeway: config.leeway))
        clock.advance(by: 240)  // 60 s left == default leeway
        #expect(tokens.needsRefresh(at: config.clock.now(), leeway: config.leeway))
    }

    @Test func codableRoundTrip() throws {
        let tokens = Tokens(accessToken: "a", refreshToken: "r", expiresAt: start)
        let decoded = try JSONDecoder().decode(Tokens.self, from: JSONEncoder().encode(tokens))
        #expect(decoded == tokens)
    }
}

@Suite struct RedactionTests {
    let access = "eyJhbGciOiJIUzI1NiJ9.payload.SECRET-ACCESS-1234"
    let refresh = "refresh-token-very-secret-abcd"

    @Test func descriptionsNeverContainSecrets() {
        let tokens = Tokens(accessToken: access, refreshToken: refresh, expiresAt: nil)
        var dumped = ""
        dump(tokens, to: &dumped)

        for output in [tokens.description, String(reflecting: tokens), "\(tokens)", dumped] {
            #expect(!output.contains("SECRET"))
            #expect(!output.contains("very-secret"))
            #expect(output.contains("•••1234"))
            #expect(output.contains("•••abcd"))
        }
    }

    @Test func shortSecretsAreFullyHidden() {
        #expect(Redaction.redact("abc123") == "•••")
        #expect(Redaction.redact("") == "•••")
    }
}

@Suite struct JWTTests {
    @Test(arguments: ["", "a.b", "a.b.c.d", "a.!!!.c", "a.\(Data("not json".utf8).base64EncodedString()).c"])
    func malformedTokensHaveNoExpiry(token: String) {
        #expect(JWT.expirationDate(of: token) == nil)
    }

    @Test func missingExpClaim() {
        #expect(JWT.expirationDate(of: makeJWT(payload: #"{"sub":"x"}"#)) == nil)
    }

    @Test func decodesBase64URLWithoutPadding() {
        // "?>?" encodes to "Pz4/" in base64 and "Pz4_" in base64url.
        #expect(JWT.base64URLDecode("Pz4_") == Data("?>?".utf8))
        // "ab" needs one padding character in standard base64.
        #expect(JWT.base64URLDecode("YWI") == Data("ab".utf8))
    }
}
