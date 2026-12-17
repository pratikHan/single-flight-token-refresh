import SwiftUI

struct ContentView: View {
    @StateObject private var model = DemoModel()

    var body: some View {
        NavigationStack {
            Form {
                session
                actions
                counters
                logSection
            }
            .navigationTitle("Reauth Demo")
        }
    }

    private var session: some View {
        Section {
            HStack {
                Text("Status")
                Spacer()
                Image(systemName: model.isLoggedIn ? "lock.open.fill" : "lock.fill")
                Text(model.isLoggedIn ? "Logged in" : "Logged out")
            }
            .foregroundStyle(model.isLoggedIn ? .green : .secondary)
            if model.isLoggedIn {
                Button("Log out", role: .destructive) { Task { await model.logout() } }
            } else {
                Button("Log in") { Task { await model.login() } }
            }
        } header: {
            Text("Session")
        } footer: {
            Text("Access tokens live \(Int(MockServer.shared.accessTokenLifetime)) s and are refreshed 5 s early. Refresh tokens rotate on every use.")
        }
    }

    private var actions: some View {
        Section {
            Button {
                Task { await model.fireRequests() }
            } label: {
                HStack {
                    Label("Fire 50 requests", systemImage: "bolt.fill")
                    if model.isBusy { Spacer(); ProgressView() }
                }
            }
            .disabled(model.isBusy)
            if let lastBatch = model.lastBatch {
                Text(lastBatch).font(.footnote).foregroundStyle(.secondary)
            }
            Button("Server rejects the access token") { model.rejectAccessToken() }
            Button("Server fails the next refresh (503)") { model.failNextRefresh() }
            Button("Server revokes the refresh token", role: .destructive) { model.revokeRefreshToken() }
        } header: {
            Text("Try it")
        } footer: {
            Text("Reject the access token, then fire 50 requests: all 50 get a 401, but only one refresh reaches the server. A 503 keeps you logged in; a revoked refresh token logs you out once.")
        }
    }

    private var counters: some View {
        Section("Counters") {
            LabeledContent("Refreshes performed", value: "\(model.refreshCount)")
            LabeledContent("Callers that joined a refresh", value: "\(model.coalescedCount)")
            LabeledContent("Token endpoint calls (server)", value: "\(model.server.tokenCalls)")
            LabeledContent("Requests accepted (server)", value: "\(model.server.accepted)")
            LabeledContent("Requests rejected with 401 (server)", value: "\(model.server.rejected)")
        }
    }

    private var logSection: some View {
        Section {
            ForEach(model.log) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text(line.text).font(.system(.footnote, design: .monospaced))
                    Text(line.date, format: .dateTime.hour().minute().second()).font(.caption2).foregroundStyle(.secondary)
                }
            }
        } header: {
            HStack {
                Text("Log (tokens are redacted)")
                Spacer()
                Button("Clear") { model.clear() }.font(.caption)
            }
        }
    }
}
