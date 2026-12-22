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
                        .disabled(testing || draft.usesTunnel || draft.portValue == nil)
                    if testing { ProgressView().controlSize(.small) }
                    if draft.usesTunnel {
                        Text("Tunnel testing arrives with MariaDB support").font(.callout).foregroundStyle(.secondary)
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
        .onChange(of: [draft.host, draft.port]) { testResult = nil }
    }

    private func test() {
        guard let port = draft.portValue.flatMap(UInt16.init(exactly:)) else { return }
        let (host, portText) = (draft.host, draft.port)
        testing = true
        testResult = nil
        Task {
            let result: String
            do {
                let ms = try await checkEndpoint(host: host, port: port, timeoutMs: 5000)
                result = "Reachable (\(ms) ms)"
            } catch CoreError.Timeout {
                result = "No answer within 5 seconds"
            } catch CoreError.Unreachable(let message), CoreError.InvalidInput(let message) {
                result = message
            } catch {
                result = error.localizedDescription
            }
            testing = false
            // The fields may have changed while we waited.
            if host == draft.host, portText == draft.port { testResult = result }
        }
    }

    private func save() {
        guard let connection = draft.connection() else { return }
        let newPassword: String? = removePassword ? "" : (password.isEmpty ? nil : password)
        model.save(connection, password: newPassword)
        if isNew {
            model.mutate { _ = $0.openTab(connection.id) }
        }
        dismiss()
    }
}
