import BambooKit
import SwiftUI

struct MariaTabView: View {
    @Bindable var session: TabSession
    let tabID: UUID

    var body: some View {
        switch session.state {
        case .connecting:
            ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            EmptyArt(title: "Not connected", message: reason, faded: true) {
                Button("Reconnect") { Task { await session.reconnect() } }
                    .buttonStyle(.bamboo)
            }
        case .ready:
            HStack(spacing: 0) {
                TableList(session: session, tabID: tabID).frame(width: 200)
                BambooRule(vertical: true)
                detail
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if session.canGoBack {
                    Button { Task { await session.goBack() } } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.bambooIcon)
                        .keyboardShortcut("[")
                        .help("Back to where the link was (⌘[)")
                        .accessibilityLabel("Back")
                }
                BambooSegmented(label: "View", selection: $session.mode,
                                segments: [("Structure", .structure), ("Content", .content), ("Query", .query)])
                if let table = session.table {
                    Text(table).fontWeight(.semibold).lineLimit(1)
                }
                Spacer()
            }
            if session.closedForInactivity {
                ReconnectedStrip(losesSession: true) { session.closedForInactivity = false }
            }
            if let error = session.errorMessage {
                ErrorStrip(text: error) { session.errorMessage = nil }
            }
            Group {
                switch session.mode {
                case .structure: StructureView(session: session)
                case .content: ContentPane(session: session)
                case .query: QueryView(session: session, tabID: tabID)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
    }
}

struct ErrorStrip: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).textSelection(.enabled)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain)
        }
        .padding(8)
        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 8))
    }
}
