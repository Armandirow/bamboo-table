import BambooKit
import SwiftUI

struct ClaudePanel: View {
    let tabID: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let chat = model.claudeChat(for: tabID) {
            ClaudeConversation(chat: chat, context: context, insert: insert)
                .id(ObjectIdentifier(chat))
        } else {
            ContentUnavailableView("Claude", systemImage: "sparkles",
                                   description: Text("Claude works with MariaDB and ClickHouse tabs for now."))
        }
    }

    /// What the tab shows, so that "this table" means something.
    private func context() -> String {
        let text = model.workspace.tabs.first { $0.id == tabID }?.text ?? ""
        var lines: [String] = []
        if let session = model.session(for: tabID) {
            if let database = session.database { lines.append("Database: \(database)") }
            if let table = session.table { lines.append("Open table: \(table)") }
        } else if let table = model.clickHouseSession(for: tabID)?.table {
            lines.append("Open table: \(table)")
        }
        if !text.isEmpty { lines.append("SQL in the editor:\n\(text.prefix(4000))") }
        return lines.joined(separator: "\n")
    }

    /// At the cursor of the tab's editor.
    private func insert(_ sql: String) {
        if let session = model.session(for: tabID) {
            session.insertion = sql
            session.mode = .query
        } else if let session = model.clickHouseSession(for: tabID) {
            session.insertion = sql
            session.view = .query
        }
    }
}

struct ClaudeConversation: View {
    @Bindable var chat: ClaudeChat
    let context: () -> String
    let insert: (String) -> Void
    @Environment(\.theme) private var theme
    @FocusState private var typing: Bool
    @Environment(UIState.self) private var ui: UIState?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if !chat.entries.isEmpty {
                Button("New conversation") { Task { await chat.clear() } }.buttonStyle(.bambooPlain)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        if chat.entries.isEmpty { welcome }
                        ForEach(chat.entries) { entry in row(entry) }
                        if chat.isBusy && chat.waiting == nil { ProgressView().controlSize(.small) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: chat.entries.last?.kind) { scroll.scrollTo("end") }
            }
            HStack(alignment: .bottom) {
                TextField("Ask about this database…", text: $chat.draft, axis: .vertical)
                    .lineLimit(1...6)
                    .bambooField()
                    .focused($typing)
                    .onSubmit(send)
                if chat.isBusy {
                    Button("Stop") { Task { await chat.stop() } }.buttonStyle(.bambooPlain)
                } else {
                    Button("Send", action: send).buttonStyle(.bamboo)
                }
            }
        }
        .padding([.horizontal, .bottom], 8)
        .onAppear {
            typing = ui?.typesToClaude == true
            ui?.typesToClaude = false
        }
        .sheet(isPresented: Binding(get: { lastQuestion != nil }, set: { _ in })) {
            if let (id, sql, place) = lastQuestion {
                ConfirmSheet(title: "Really run what Claude wrote?", sql: sql,
                             note: "This may not be possible to undo.\(place.map { " It runs in \($0)." } ?? "")",
                             action: "Run", isLast: true, confirm: { _ in chat.answer(id, allow: true) },
                             cancel: { chat.answer(id, allow: false) })
            }
        }
    }

    /// A statement accepted once that needs it again.
    private var lastQuestion: (id: Int, sql: String, place: String?)? {
        guard let entry = chat.entries.last(where: { $0.id == chat.waiting }),
              case .query(let sql, .waiting(let given, _, _, let place)) = entry.kind, given > 0 else { return nil }
        return (entry.id, sql, place)
    }

    private var welcome: some View {
        Text("""
        Ask for stats on a table, a join, or why a query is slow.

        Claude can list tables and run queries that read. On MariaDB it can also propose changes, which run only if \
        you accept them. It never removes data. Your questions, the table and column names, the SQL in \
        the editor and the rows its queries return are sent to Anthropic.
        """)
        .foregroundStyle(.secondary)
    }

    private func send() {
        guard !chat.isBusy else { return }
        let text = chat.draft
        chat.draft = ""
        Task { await chat.send(text, context: context()) }
    }

    @ViewBuilder private func row(_ entry: ClaudeChat.Entry) -> some View {
        switch entry.kind {
        case .user(let text):
            Text(text)
                .textSelection(.enabled)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(theme.field), in: .rect(cornerRadius: 8))
        case .claude(let text):
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(messageBlocks(text).enumerated()), id: \.offset) { _, block in
                    switch block {
                    case .text(let text): Text(formatted(text)).textSelection(.enabled)
                    case .code(let code): codeBlock(code)
                    case .table(let rows): table(rows)
                    }
                }
            }
        case .query(let sql, let state):
            query(entry.id, sql, state)
        case .note(let text):
            Label(text, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).textSelection(.enabled)
        }
    }

    private func table(_ rows: [[String]]) -> some View {
        ScrollView(.horizontal) {
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 4) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            Text(formatted(cell)).fontWeight(index == 0 ? .semibold : .regular).fixedSize()
                        }
                    }
                    if index == 0 { BambooRule() }
                }
            }
            .textSelection(.enabled)
            .padding(.bottom, 6)
        }
    }

    /// Bold, italics and `code`. No links: one could carry data away when clicked.
    private func formatted(_ text: String) -> AttributedString {
        var string = (try? AttributedString(markdown: text,
                                            options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            ?? AttributedString(text)
        for run in string.runs where run.link != nil { string[run.range].link = nil }
        return string
    }

    private func codeBlock(_ code: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(code).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
            HStack {
                Button("Copy") { copyToClipboard(code) }
                Button("To editor") { insert(code) }
            }
            .buttonStyle(.bambooPlain)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(theme.field), in: .rect(cornerRadius: 8))
    }

    private func query(_ id: Int, _ sql: String, _ state: ClaudeChat.QueryState) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            codeBlock(sql)
            switch state {
            case .waiting(let given, _, let kind, let place):
                if kind == .unknown {
                    Label("BambooTable does not recognise this statement. It could remove data.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if kind == .wideUpdate {
                    Label("It has no WHERE, so it changes every row.",
                          systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                // The second question is a sheet.
                if given == 0 {
                    if let place { Text("It runs in \(place).").foregroundStyle(.secondary) }
                    HStack {
                        Text(kind == .read ? "Run this query?" : "Run this change?").fontWeight(.semibold)
                        Button("Run") { chat.answer(id, allow: true) }.buttonStyle(.bamboo)
                        Button("Don't run") { chat.answer(id, allow: false) }.buttonStyle(.bambooPlain)
                    }
                }
            case .running:
                Text("Running…").foregroundStyle(.secondary)
            case .done(let preview, let rows):
                DisclosureGroup("\(rows) rows") {
                    ScrollView(.horizontal) {
                        Text(preview).font(.system(size: 10, design: .monospaced)).textSelection(.enabled)
                    }
                }
                .foregroundStyle(.secondary)
            case .changed(let rows):
                Text("\(rows) rows affected").foregroundStyle(.secondary)
            case .refused:
                Text("Not run").foregroundStyle(.secondary)
            case .failed(let reason):
                Text(reason).foregroundStyle(.orange).textSelection(.enabled)
            }
        }
    }
}
