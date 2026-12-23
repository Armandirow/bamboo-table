import AppKit
import BambooKit
import SwiftUI

/// Moving through a table, a page at a time.
struct PageBar: View {
    let session: TabSession
    @State private var typed = ""
    @FocusState private var typing: Bool
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            button("First page", "backward.end", enabled: session.page > 0) { await session.go(toPage: 0) }
            button("Previous page", "chevron.left", enabled: session.page > 0) {
                await session.go(toPage: session.page - 1)
            }
            TextField("Page", text: $typed)
                .labelsHidden()
                .textFieldStyle(.plain)
                .multilineTextAlignment(.center)
                .frame(width: 48)
                .padding(.vertical, 4)
                .background(Color(theme.field), in: .rect(cornerRadius: 8))
                .focused($typing)
                .onSubmit {
                    if let number = Int(typed.filter(\.isNumber)) { move { await session.go(toPage: number - 1) } }
                    typing = false
                }
            if let pages = session.pageCount {
                Text("of \(session.exactRows == nil ? "~" : "")\(pages.formatted())").fixedSize()
            }
            button("Next page", "chevron.right", enabled: session.hasNextPage) {
                await session.go(toPage: session.page + 1)
            }
            button("Last page", "forward.end", enabled: session.hasNextPage) { await session.goToLastPage() }

            Text(rows).foregroundStyle(.secondary).lineLimit(1).padding(.leading, 6)
            if session.isCounting {
                ProgressView().controlSize(.small)
            } else if session.exactRows == nil, session.content != nil {
                Button("Count") { Task { await session.countRows() } }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(theme.accent))
                    .fixedSize()
                    .help("Count the matching rows exactly. This can take a while on large tables.")
            }
        }
        .onChange(of: session.page, initial: true) { typed = String(session.page + 1) }
        .onChange(of: typing) { if !typing { typed = String(session.page + 1) } }
    }

    private var rows: String {
        let shown = session.content?.rows.count ?? 0
        let first = session.page * TabSession.pageSize
        let range = shown == 0 ? "No rows" : "\((first + 1).formatted())–\((first + shown).formatted())"
        if let total = session.exactRows { return "\(range) of \(total.formatted())" }
        if let total = session.estimatedRows, total > first + shown { return "\(range) of ~\(total.formatted())" }
        return range
    }

    private func button(_ title: String, _ icon: String, enabled: Bool,
                        action: @escaping @MainActor () async -> Void) -> some View {
        Button(title, systemImage: icon) { move(action) }
            .labelStyle(.iconOnly)
            .buttonStyle(.bambooIcon)
            .help(title)
            .disabled(!enabled || session.isLoading)
    }

    private func move(_ action: @escaping @MainActor () async -> Void) {
        // Ends a cell being edited, so that its value is kept before the rows change.
        if NSApp.keyWindow?.firstResponder is NSTextView { NSApp.keyWindow?.makeFirstResponder(nil) }
        Task { await action() }
    }
}
