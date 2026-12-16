import Foundation

/// A fake HTTP server for one test. Requests to `https://<id>.api.test` and
/// `https://<id>.other.test` reach `handler` through ``StubURLProtocol``, so
/// tests running in parallel each talk to their own server.
package final class StubServer: @unchecked Sendable {
    package struct Response {
        package var status = 200
        package var headers: [String: String] = [:]
        package var body = Data()
    }

    package typealias Handler = @Sendable (URLRequest) -> Response

    package let id = UUID().uuidString.lowercased()
    package var apiHost: String { "\(id).api.test" }
    package var otherHost: String { "\(id).other.test" }
    package func url(_ host: String, _ path: String = "/", scheme: String = "https") -> URL {
        URL(string: "\(scheme)://\(host)\(path)")!
    }

    package let session: URLSession
    private let lock = NSLock()
    private var handler: Handler
    private var received: [URLRequest] = []

    package init(_ handler: @escaping Handler = { _ in Response() }) {
        self.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        session = URLSession(configuration: configuration)
        StubURLProtocol.register(self)
    }

    deinit { StubURLProtocol.unregister(id) }

    /// Every request the server received, in order.
    package var requests: [URLRequest] { lock.withLock { received } }
    /// The `Authorization` header of each request (`nil` when absent).
    package var authorizations: [String?] { requests.map { $0.value(forHTTPHeaderField: "Authorization") } }

    package func respond(with handler: @escaping Handler) { lock.withLock { self.handler = handler } }

    fileprivate func handle(_ request: URLRequest) -> Response {
        lock.withLock {
            received.append(request)
            return handler
        }(request)
    }
}

extension StubServer.Response {
    package static func status(_ status: Int, headers: [String: String] = [:], _ body: String = "") -> Self {
        Self(status: status, headers: headers, body: Data(body.utf8))
    }

    package static func redirect(to url: URL) -> Self {
        Self(status: 302, headers: ["Location": url.absoluteString])
    }
}

/// Routes requests to the ``StubServer`` named by the first label of the host.
package final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var servers: [String: StubServer] = [:]

    static func register(_ server: StubServer) { lock.withLock { servers[server.id] = server } }
    static func unregister(_ id: String) { lock.withLock { servers[id] = nil } }

    private static func server(for request: URLRequest) -> StubServer? {
        guard let id = request.url?.host?.lowercased().split(separator: ".").first else { return nil }
        return lock.withLock { servers[String(id)] }
    }

    package override class func canInit(with request: URLRequest) -> Bool { true }
    package override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    package override func stopLoading() {}

    package override func startLoading() {
        guard let server = Self.server(for: request) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let stub = server.handle(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: stub.status, httpVersion: "HTTP/1.1", headerFields: stub.headers)!

        if let location = stub.headers["Location"], let target = URL(string: location) {
            // Like the real HTTP loader, keep every header of the original request.
            var redirected = request
            redirected.url = target
            client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: stub.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension URLRequest {
    /// The body as the server received it. `URLSession` hands a `URLProtocol`
    /// the body as a stream, not as `httpBody`.
    package var receivedBody: Data {
        if let httpBody { return httpBody }
        guard let stream = httpBodyStream else { return Data() }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while case let count = stream.read(&buffer, maxLength: buffer.count), count > 0 {
            data.append(buffer, count: count)
        }
        return data
    }

    /// The `application/x-www-form-urlencoded` body as a dictionary.
    package var formFields: [String: String] {
        let pairs = String(decoding: receivedBody, as: UTF8.self).split(separator: "&").map { pair in
            pair.split(separator: "=", maxSplits: 1).map { String($0).removingPercentEncoding ?? "" }
        }
        return Dictionary(uniqueKeysWithValues: pairs.map { ($0[0], $0.count > 1 ? $0[1] : "") })
    }
}
