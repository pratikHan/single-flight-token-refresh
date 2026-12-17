import Foundation
import Reauth

@MainActor
final class DemoModel: ObservableObject {
    struct LogLine: Identifiable {
        let id = UUID()
        let date = Date()
        let text: String
    }

    @Published private(set) var isLoggedIn = false
    @Published private(set) var isBusy = false
    @Published private(set) var refreshCount = 0
    @Published private(set) var coalescedCount = 0
    @Published private(set) var server = MockServer.Stats()
    @Published private(set) var lastBatch: String?
    @Published private(set) var log: [LogLine] = []

    let auth: AuthCoordinator
    let api: AuthenticatedSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [MockURLProtocol.self]
        let session = URLSession(configuration: configuration)

        // The log hook can be called from any thread; a stream carries the
        // (already redacted) lines to the main actor.
        let (logLines, logSink) = AsyncStream.makeStream(of: String.self)
        auth = AuthCoordinator(
            store: InMemoryTokenStore(),
            refresher: .oauth2(tokenURL: MockServer.tokenURL, clientID: "reauth-demo", session: session),
            configuration: .init(leeway: 5, log: { logSink.yield($0) })
        )
        api = AuthenticatedSession(coordinator: auth, authorizedHosts: [MockServer.apiHost], session: session)

        Task { [weak self] in
            for await line in logLines { self?.append(line) }
        }
        Task { [weak self, auth] in
            for await event in await auth.events() {
                guard let self else { return }
                switch event {
                case .loggedIn: isLoggedIn = true
                case .loggedOut, .sessionExpired: isLoggedIn = false
                default: break
                }
                append("Event: \(event)")
            }
        }
    }

    // MARK: - Actions

    func login() async {
        let tokens = MockServer.shared.login()
        await auth.login(Tokens(accessToken: tokens.accessToken, refreshToken: tokens.refreshToken, expiresIn: tokens.expiresIn, receivedAt: Date()))
        // Set directly too: the event subscription may not be running yet.
        isLoggedIn = true
        await updateCounters()
    }

    func logout() async {
        await auth.logout()
        isLoggedIn = false
        await updateCounters()
    }

    /// Sends `count` requests at once. However many find the token expired
    /// or rejected, the server should see a single refresh.
    func fireRequests(_ count: Int = 50) async {
        isBusy = true
        defer { isBusy = false }
        let api = api
        let failures = await withTaskGroup(of: String?.self) { group in
            for _ in 0..<count {
                group.addTask {
                    do {
                        let (_, response) = try await api.data(for: URLRequest(url: MockServer.profileURL))
                        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                        return status == 200 ? nil : "HTTP \(status)"
                    } catch {
                        return "\(error)"
                    }
                }
            }
            var failures: [String] = []
            for await case let failure? in group { failures.append(failure) }
            return failures
        }
        let summary = "\(count - failures.count)/\(count) succeeded"
        lastBatch = failures.isEmpty ? summary : "\(summary) · \(Set(failures).sorted().joined(separator: ", "))"
        append("Batch: \(lastBatch!)")
        await updateCounters()
    }

    func rejectAccessToken() {
        MockServer.shared.rejectCurrentAccessToken()
        append("Server: current access token rejected")
    }

    func revokeRefreshToken() {
        MockServer.shared.revokeRefreshToken()
        append("Server: refresh token revoked")
    }

    func failNextRefresh() {
        MockServer.shared.failNextRefreshWithOutage()
        append("Server: next refresh will fail with 503")
    }

    func clear() {
        log.removeAll()
        lastBatch = nil
        MockServer.shared.resetStats()
        server = MockServer.shared.stats
    }

    // MARK: - Helpers

    private func updateCounters() async {
        refreshCount = await auth.refreshCount
        coalescedCount = await auth.coalescedCount
        server = MockServer.shared.stats
    }

    private func append(_ text: String) {
        log.insert(LogLine(text: text), at: 0)
        if log.count > 200 { log.removeLast() }
    }
}
