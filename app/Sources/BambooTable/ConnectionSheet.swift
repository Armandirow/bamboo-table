import BambooCore
import BambooKit
import SwiftUI

struct ConnectionSheet: View {
    @State var draft: ConnectionDraft
    let isNew: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var removePassword = false
    @State private var testing = false
    @State private var testResult: String?

    @State private var confirmingDiscard = false

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    TextField("Name", text: $draft.name)
                    Picker("Database", selection: Binding(get: { draft.engine }, set: { draft.setEngine($0) })) {
                        ForEach(Engine.allCases, id: \.self) { Text($0.displayName).tag($0) }
                    }
                    Picker("Group", selection: $draft.groupID) {
                        ForEach(model.workspace.groups) { Text($0.name).tag($0.id) }
                    }
                }
                Section("Server") {
                    TextField("Host", text: $draft.host)
                    TextField("Port", text: $draft.port)
                    TextField("User", text: $draft.user)
                    SecureField(draft.engine == .elasticsearch ? "API key or password" : "Password",
                                text: $password, prompt: Text(isNew ? "" : "Unchanged"))
                        .disabled(removePassword)
                    if !isNew {
                        Toggle("Remove saved password", isOn: $removePassword)
                    }
                    TextField("Default database", text: $draft.database)
                    Toggle("Use TLS", isOn: Binding(get: { draft.usesTLS }, set: { draft.setTLS($0) }))
                }
                Section("SSH tunnel") {
                    Toggle("Connect through SSH", isOn: $draft.usesTunnel)
                    if draft.usesTunnel {
                        TextField("SSH host or config alias", text: $draft.tunnelHost)
                        TextField("SSH user", text: $draft.tunnelUser)
                        TextField("SSH port", text: $draft.tunnelPort)
                    }
                }
            }
            .formStyle(.grouped)

            VStack(alignment: .leading, spacing: 8) {
                if let problem = draft.errors.first {
                    Text(problem).foregroundStyle(.secondary).font(.callout)
                }
                HStack {
                    Button("Test connection") { test() }
                        .disabled(testing || draft.portValue == nil || (draft.usesTunnel && draft.engine != .mariadb) || draft.connection() == nil)
                    if testing { ProgressView().controlSize(.small) }
                    if draft.usesTunnel && draft.engine != .mariadb {
                        Text("Tunnel testing works for MariaDB only so far").font(.callout).foregroundStyle(.secondary)
                    } else if let testResult {
                        Text(testResult).font(.callout).lineLimit(2)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("Save") { save() }
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.connection() == nil)
                }
            }
            .padding()
        }
        .frame(width: 520, height: 620)
        .confirmationDialog("Discard unwritten changes?", isPresented: $confirmingDiscard) {
            Button("Save and discard", role: .destructive) { save(discarding: true) }
        } message: {
            Text("Tabs of this connection hold edits that were never written. Saving reconnects them and drops the edits.")
        }
        .onChange(of: draft) { testResult = nil }
        .onChange(of: password) { testResult = nil }
    }

    /// MariaDB logs in, through the tunnel if any; other engines only check the port.
    private func test() {
        guard let connection = draft.connection() else { return }
        let tested = (draft, password)
        let typed = removePassword ? "" : password
        let secret = typed.isEmpty && !removePassword ? model.storedPassword(connection.id) : typed
        testing = true
        testResult = nil
        Task {
            let result = connection.engine == .mariadb
                ? await model.testLogin(connection, password: secret)
                : await reachability(connection)
            testing = false
            // The fields may have changed while we waited.
            if tested == (draft, password) { testResult = result }
        }
    }

    private func reachability(_ connection: Connection) async -> String {
        guard let port = UInt16(exactly: connection.port) else { return "Invalid port" }
        do {
            let ms = try await checkEndpoint(host: connection.host, port: port, timeoutMs: 5000)
            return "Reachable (\(ms) ms)"
        } catch {
            return message(of: error)
        }
    }

    private func save(discarding: Bool = false) {
        guard let connection = draft.connection() else { return }
        let newPassword: String? = removePassword ? "" : (password.isEmpty ? nil : password)
        // A changed connection starts a new session, which would drop unwritten edits.
        let changed = newPassword != nil || model.workspace.connection(connection.id) != connection
        if !discarding, changed, model.pendingChanges(connection: connection.id) > 0 {
            confirmingDiscard = true
            return
        }
        model.save(connection, password: newPassword)
        if isNew {
            model.mutate { _ = $0.openTab(connection.id) }
        }
        dismiss()
    }
}
