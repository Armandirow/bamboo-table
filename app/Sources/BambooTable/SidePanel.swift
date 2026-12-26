import BambooKit
import SwiftUI

/// The selected row of the grid on screen, as the right panel shows it.
struct ShownRow {
    /// The grid it comes from.
    let owner: UUID
    let fields: [RowField]
    var backlinks: [Backlink] = []
    /// Follows a link that stays in this connection. Nil when there are none.
    var follow: (@MainActor (RowField, ColumnLink) -> Void)?
    var openBacklink: @MainActor (Backlink, String) -> Void = { _, _ in }
    /// Reads linked rows into the panel.
    var session: TabSession?
}

private struct TellsRow: ViewModifier {
    let row: (UUID) -> ShownRow
    @State private var owner = UUID()
    @Environment(UIState.self) private var ui: UIState?

    private struct Told: Equatable {
        let fields: [RowField]
        let backlinks: [Backlink]
    }

    func body(content: Content) -> some View {
        let row = row(owner)
        content
            .onChange(of: Told(fields: row.fields, backlinks: row.backlinks), initial: true) { ui?.row = row }
            .onDisappear { if ui?.row?.owner == owner { ui?.row = nil } }
    }
}

extension View {
    /// Shows a grid's selected row in the right panel.
    func tellsRow(_ row: @escaping (UUID) -> ShownRow) -> some View { modifier(TellsRow(row: row)) }
}

private struct OpensClaude: ViewModifier {
    let isQuery: Bool
    @Environment(UIState.self) private var ui: UIState?

    func body(content: Content) -> some View {
        content.onChange(of: isQuery, initial: true) { if isQuery { ui?.showsClaude = true } }
    }
}

extension View {
    /// Turns the right panel to Claude on the way to a query, where no row is selected yet.
    func opensClaude(when isQuery: Bool) -> some View { modifier(OpensClaude(isQuery: isQuery)) }
}

/// Query, at the right of a tab's header: apart from the views of the table on screen.
struct QueryTab<Value: Hashable>: View {
    @Binding var selection: Value
    let value: Value

    var body: some View {
        BambooSegmented(label: "Query", selection: $selection, segments: [("Query", value)])
    }
}

/// The right panel: the selected row with what it is linked to, or Claude.
struct SidePanel: View {
    let tabID: UUID
    @Environment(UIState.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BambooSegmented(label: "Right panel", selection: showsClaude,
                            segments: [("Row details", false), ("Claude", true)], fills: true)
                .padding(.horizontal, 8)
            if ui.showsClaude {
                ClaudePanel(tabID: tabID)
            } else if let row = ui.row, !row.fields.isEmpty {
                RowPanel(row: row, showsLinks: Bindable(ui).showsLinks).environment(\.linkSession, row.session)
            } else {
                ContentUnavailableView("No row selected", systemImage: "sidebar.right",
                                       description: Text("Click a line to see it here."))
            }
        }
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var showsClaude: Binding<Bool> {
        Binding { ui.showsClaude } set: {
            ui.typesToClaude = $0 && !ui.showsClaude
            ui.showsClaude = $0
        }
    }
}
