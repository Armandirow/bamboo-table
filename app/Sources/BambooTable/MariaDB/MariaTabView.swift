import BambooKit
import SwiftUI

struct MariaTabView: View {
    @Bindable var session: TabSession

    var body: some View {
        switch session.state {
        case .connecting:
            ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            ContentUnavailableView {
                Label("Not connected", systemImage: "bolt.slash")
            } description: {
                Text(reason).textSelection(.enabled)
            } actions: {
                Button("Reconnect") { Task { await session.reconnect() } }
                    .buttonStyle(.borderedProminent)
            }
        case .ready:
            HStack(spacing: 0) {
                TableList(session: session).frame(width: 200)
                Divider()
                detail
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("View", selection: $session.mode) {
                    Text("Structure").tag(ViewMode.structure)
                    Text("Content").tag(ViewMode.content)
                    Text("Query").tag(ViewMode.query)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                if let table = session.table {
                    Text(table).fontWeight(.semibold).lineLimit(1)
                }
                Spacer()
            }
            if let error = session.errorMessage {
                ErrorStrip(text: error) { session.errorMessage = nil }
            }
            Group {
                switch session.mode {
                case .structure: StructureView(session: session)
                case .content: ContentPane(session: session)
                case .query: ContentUnavailableView("Queries come next", systemImage: "terminal")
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
        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 6))
    }
}
