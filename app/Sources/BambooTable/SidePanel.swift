import BambooKit
import SwiftUI

/// The selected row of the grid on screen, as the right panel shows it.
struct ShownRow {
    /// The grid it comes from.
    let owner: UUID
    let fields: [RowField]
    let part: Binding<RowPart>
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

enum PanelPart: Hashable { case details, links, claude }

/// The right panel: the selected row, what it is linked to, and Claude.
struct SidePanel: View {
    let tabID: UUID
    @Environment(UIState.self) private var ui

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            BambooSegmented(label: "Right panel", selection: part,
                            segments: [("Row details", .details), ("Linked items", .links), ("Claude", .claude)], fills: true)
                .padding(.horizontal, 8)
            if ui.showsClaude {
                ClaudePanel(tabID: tabID)
            } else if let row = ui.row, !row.fields.isEmpty {
                RowPanel(row: row).environment(\.linkSession, row.session)
            } else {
                ContentUnavailableView("No row selected", systemImage: "sidebar.right",
                                       description: Text("Click a line to see it here."))
            }
        }
        .padding(.top, 8)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var part: Binding<PanelPart> {
        Binding {
            if ui.showsClaude { return .claude }
            return (ui.row?.part.wrappedValue ?? ui.rowPart) == .links ? .links : .details
        } set: { part in
            ui.showsClaude = part == .claude
            guard part != .claude else { return }
            ui.rowPart = part == .links ? .links : .details
            ui.row?.part.wrappedValue = ui.rowPart
        }
    }
}
