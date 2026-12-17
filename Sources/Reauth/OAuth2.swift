import Foundation

extension Refresher {
    /// The OAuth 2.0 `refresh_token` grant (RFC 6749 §6) for a public client,
    /// such as a mobile app, which has no client secret.
    ///
    /// Error responses are thrown as ``TokenEndpointError``, so the default
    /// ``FailureClassifier`` logs the user out on `invalid_grant`.
    ///
    /// - Parameters:
    ///   - tokenURL: the token endpoint.
    ///   - clientID: the app's OAuth client ID.
    ///   - scopes: sent as `scope` to ask for fewer scopes than the original
    ///     grant. Empty keeps the original scopes.
    ///   - additionalParameters: extra form fields, such as `resource`.
    ///   - session: sends the token request.
    ///   - clock: dates the expiry of the new access token.
    public static func oauth2(
        tokenURL: URL,
        clientID: String,
        scopes: [String] = [],
        additionalParameters: [String: String] = [:],
        session: URLSession = .shared,
        clock: AuthClock = .system
    ) -> Refresher {
        Refresher { refreshToken in
            var parameters = additionalParameters
            parameters["grant_type"] = "refresh_token"
            parameters["refresh_token"] = refreshToken
            parameters["client_id"] = clientID
            if !scopes.isEmpty { parameters["scope"] = scopes.joined(separator: " ") }
            return try await TokenEndpoint.requestTokens(from: tokenURL, parameters: parameters, session: session, clock: clock)
        }
    }
}

/// Sends a token request and decodes the token response (RFC 6749 §5).
/// Shared with `ReauthPKCE` for the authorization code grant.
package enum TokenEndpoint {
    package static func requestTokens(
        from url: URL,
        parameters: [String: String],
        session: URLSession,
        clock: AuthClock
    ) async throws -> Tokens {
        // `expires_in` counts from when the server answered, which is after
        // the request was sent, so the send time errs on the safe side.
        let sentAt = clock.now()
        let (data, response) = try await session.data(for: makeRequest(url: url, parameters: parameters))
        return try decodeTokens(data, response, receivedAt: sentAt)
    }

    package static func makeRequest(url: URL, parameters: [String: String]) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data(formEncode(parameters).utf8)
        return request
    }

    /// Error responses are thrown as ``TokenEndpointError``.
    package static func decodeTokens(_ data: Data, _ response: URLResponse, receivedAt: Date) throws -> Tokens {
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            let body = try? JSONDecoder().decode(ErrorResponse.self, from: data)
            throw TokenEndpointError(statusCode: response.statusCode, code: body?.error, message: body?.error_description)
        }
        let body = try JSONDecoder().decode(TokenResponse.self, from: data)
        return Tokens(accessToken: body.access_token, refreshToken: body.refresh_token, expiresIn: body.expires_in, receivedAt: receivedAt)
    }

    /// `application/x-www-form-urlencoded` (also used for URL queries), with
    /// keys sorted so the result is predictable. Everything except RFC 3986
    /// unreserved characters is escaped.
    package static func formEncode(_ parameters: [String: String]) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let escape = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        return parameters.sorted { $0.key < $1.key }.map { "\(escape($0.key))=\(escape($0.value))" }.joined(separator: "&")
    }

    private struct TokenResponse: Decodable {
        var access_token: String
        var refresh_token: String?
        var expires_in: TimeInterval?

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            access_token = try container.decode(String.self, forKey: .access_token)
            refresh_token = try container.decodeIfPresent(String.self, forKey: .refresh_token)
            // Some servers send `"expires_in": "3600"`.
            expires_in = (try? container.decodeIfPresent(TimeInterval.self, forKey: .expires_in))
                ?? (try? container.decodeIfPresent(String.self, forKey: .expires_in)).flatMap { $0.flatMap(TimeInterval.init) }
        }

        enum CodingKeys: CodingKey { case access_token, refresh_token, expires_in }
    }

    private struct ErrorResponse: Decodable {
        var error: String
        var error_description: String?
    }
}
