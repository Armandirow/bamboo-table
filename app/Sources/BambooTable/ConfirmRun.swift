import BambooKit
import SwiftUI

/// One question before something runs. The last of two looks different and defaults to Cancel.
struct ConfirmSheet: View {
    let title: String
    let sql: String
    let note: String
    let action: String
    /// The second question, whose buttons trade places so that a double click does not answer both.
    let isLast: Bool
    var nameToType: String?
    let confirm: (String) -> Void
    let cancel: () -> Void
    @State private var typed = ""
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLast {
                Label(title, systemImage: "exclamationmark.triangle.fill").font(.headline).foregroundStyle(.red)
            } else {
                Text(title).font(.headline)
            }
            ScrollView {
                Text(sql)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .background(Color(theme.field), in: .rect(cornerRadius: 8))
            Text(note).font(.callout).foregroundStyle(.secondary)
            if let nameToType {
                Text("Type \(Text(nameToType).bold().monospaced()) to go on.")
                TextField(nameToType, text: $typed).bambooField().accessibilityLabel("Name to type")
            }
            HStack {
                if isLast {
                    run
                    Spacer()
                    Button("Cancel", action: cancel).buttonStyle(.bamboo).keyboardShortcut(.defaultAction)
                } else {
                    Spacer()
                    Button("Cancel", action: cancel).buttonStyle(.bambooPlain)
                    run
                }
            }
        }
        .padding(16)
        .frame(width: 520, height: 320)
        .onExitCommand(perform: cancel)
        .interactiveDismissDisabled()
        .themedSheet(model.workspace.activeGroup)
    }

    private var run: some View {
        Button(action) { confirm(typed) }
            .buttonStyle(.bambooDanger)
            .disabled(nameToType.map { typed.trimmingCharacters(in: .whitespaces) != $0 } ?? false)
    }
}

extension View {
    /// Asks about a statement as many times as it takes.
    func confirmsRun(_ pending: PendingRun?, in database: String?, confirm: @escaping (String) -> Void,
                     decline: @escaping () -> Void) -> some View {
        sheet(isPresented: Binding(get: { pending != nil }, set: { _ in })) {
            if let pending {
                let isLast = pending.given > 0
                ConfirmSheet(title: isLast ? "Really run it?" : "Run this statement?", sql: pending.statement,
                             note: note(pending, database), action: "Run", isLast: isLast,
                             nameToType: pending.nameToType, confirm: confirm, cancel: decline)
                    .id(pending.given)
            }
        }
    }

    private func note(_ pending: PendingRun, _ database: String?) -> String {
        let place = "It runs in \(database ?? "the default database")."
        return switch pending.review.kind {
        case .read: "It only reads. \(place)"
        case .change: "It changes data. \(place)"
        case .wideUpdate: "It has no WHERE, so it changes every row. \(place)"
        case .removal: "It removes data, and this cannot be undone. \(place)"
        case .unknown: "BambooTable does not recognise this statement. It could remove data. \(place)"
        }
    }
}
