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
    /// Waiting for the user to unlock the passwords.
    @State private var saving = false
    @State private var testResult: String?

    @State private var confirmingDiscard = false
    @State private var showsData = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 10) {
                    Text(isNew ? "New connection" : "Edit connection")
                        .font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                    engines
                    if draft.takesHints {
                        BambooSegmented(label: "Page", selection: $showsData,
                                        segments: [("Connection", false), ("Data", true)], fills: true)
                    }
                    if draft.takesHints, showsData {
                        HintsEditor(draft: $draft, targets: linkTargets)
                    } else {
                        fields
                    }
                }
                .padding([.horizontal, .top])
                .padding(.bottom, 4)
            }

            VStack(alignment: .leading, spacing: 8) {
                if let problem = draft.errors.first {
                    Text(problem).foregroundStyle(.secondary).font(.callout)
                }
                HStack {
                    Button("Test connection") { test() }
                        .buttonStyle(.bambooPlain)
                        .disabled(testing || draft.portValue == nil || draft.connection() == nil)
                    if testing { ProgressView().controlSize(.small) }
                    if let testResult {
                        Text(testResult).font(.callout).lineLimit(2)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) { dismiss() }
                        .buttonStyle(.bambooPlain)
                        .keyboardShortcut(.cancelAction)
                    Button("Save") { save() }
                        .buttonStyle(.bamboo)
                        .keyboardShortcut(.defaultAction)
                        .disabled(draft.connection() == nil)
                }
            }
            .padding()
        }
        .disabled(saving)
        .frame(width: 560, height: 620)
        .themedSheet(model.workspace.groups.first { $0.id == draft.groupID })
        .confirmationDialog("Discard unwritten changes?", isPresented: $confirmingDiscard) {
            Button("Save and discard", role: .destructive) { save(discarding: true) }
        } message: {
            Text("Tabs of this connection hold edits that were never written. Saving reconnects them and drops the edits.")
        }
        .onChange(of: draft) { old, new in
            // What the data means does not change how to log in.
            var old = old
            (old.links, old.valueNames, old.traced) = (new.links, new.valueNames, new.traced)
            if old != new { testResult = nil }
        }
        .onChange(of: password) { testResult = nil }
    }

    private var linkTargets: [Connection] {
        let own = draft.connectionID
        return model.workspace.connections.filter { $0.groupID == draft.groupID && $0.engine == .mariadb && $0.id != own }
    }

    private var engines: some View {
        HStack(spacing: 8) {
            ForEach(Engine.allCases, id: \.self) { engine in
                EngineChip(engine: engine, selected: draft.engine == engine) { draft.setEngine(engine) }
            }
        }
        .padding(.bottom, 4)
    }

    @ViewBuilder private var fields: some View {
        FormRow("Name") { TextField("Name", text: $draft.name, prompt: Text("")).bambooInput() }
        FormRow("Group") {
            BambooPicker(title: "Group",
                         current: model.workspace.groups.first { $0.id == draft.groupID }?.name ?? "",
                         selection: $draft.groupID) {
                ForEach(model.workspace.groups) { Text($0.name).tag($0.id) }
            }
        }
        FormRow("Host") { TextField("Host", text: $draft.host, prompt: Text("")).bambooInput() }
        FormRow("Port") { TextField("Port", text: $draft.port, prompt: Text("")).bambooInput() }
        FormRow("User") { TextField("User", text: $draft.user, prompt: Text("")).bambooInput() }
        FormRow(draft.engine == .elasticsearch ? "API key" : "Password") {
            SecureField(draft.engine == .elasticsearch ? "API key or password" : "Password",
                        text: $password, prompt: Text(isNew ? "" : "Unchanged"))
                .bambooInput()
                .disabled(removePassword)
        }
        if !isNew {
            FormRow("") { Toggle("Remove saved password", isOn: $removePassword).toggleStyle(.switch) }
        }
        if draft.engine != .elasticsearch {
            FormRow("Database") {
                TextField("Default database", text: $draft.database,
                          prompt: Text(draft.engine == .redis ? "0" : "").foregroundStyle(.secondary))
                    .bambooInput()
            }
        }
        if draft.engine == .redis {
            FormRow("Queue prefix") {
                TextField("Queue prefix", text: $draft.queuePrefix, prompt: Text("bull").foregroundStyle(.secondary))
                    .bambooInput()
            }
        }
        FormRow("TLS") {
            Toggle("Use TLS", isOn: Binding(get: { draft.usesTLS }, set: { draft.setTLS($0) }))
                .toggleStyle(.switch).labelsHidden()
        }
        FormRow("SSH tunnel") {
            Toggle("Connect through SSH", isOn: $draft.usesTunnel).toggleStyle(.switch).labelsHidden()
        }
        if draft.usesTunnel {
            FormRow("SSH host") { TextField("Host or config alias", text: $draft.tunnelHost, prompt: Text("Host or config alias").foregroundStyle(.secondary)).bambooInput() }
            FormRow("SSH user") { TextField("SSH user", text: $draft.tunnelUser, prompt: Text("")).bambooInput() }
            FormRow("SSH port") { TextField("SSH port", text: $draft.tunnelPort, prompt: Text("")).bambooInput() }
        }
    }

    /// Logs in, through the tunnel if any.
    private func test() {
        guard let connection = draft.connection() else { return }
        let tested = (draft, password)
        let typed = removePassword ? "" : password
        testing = true
        testResult = nil
        Task {
            let result: String
            do {
                let secret = typed.isEmpty && !removePassword ? try await model.storedPassword(connection.id) : typed
                result = await model.testLogin(connection, password: secret)
            } catch {
                result = message(of: error)
            }
            testing = false
            // The fields may have changed while we waited.
            if tested == (draft, password) { testResult = result }
        }
    }

    private func save(discarding: Bool = false) {
        guard let connection = draft.connection() else { return }
        let newPassword: String? = removePassword ? "" : (password.isEmpty ? nil : password)
        // A changed connection starts a new session, which would drop unwritten edits.
        let changed = newPassword != nil || model.workspace.connection(connection.id)?.connectsLike(connection) != true
        if !discarding, changed, model.pendingChanges(connection: connection.id) > 0 {
            confirmingDiscard = true
            return
        }
        saving = true
        Task {
            defer { saving = false }
            do {
                if !password.isEmpty, !removePassword { try await model.prepareToStorePassword() }
            } catch {
                testResult = message(of: error)
                return
            }
            model.save(connection, password: newPassword)
            if isNew {
                model.mutate { _ = $0.openTab(connection.id) }
            }
            dismiss()
        }
    }
}

/// One of the four engines to choose from; all the same size.
private struct EngineChip: View {
    let engine: Engine
    let selected: Bool
    let choose: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        Button(action: choose) {
            HStack(spacing: 5) {
                EngineBadge(engine: engine)
                Text(engine.displayName).font(.system(size: 12)).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 32)
            .background(Color(theme.field), in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(selected ? theme.accent : theme.line), lineWidth: selected ? 2 : 1)
            }
            .contentShape(.rect(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
