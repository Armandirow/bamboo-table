import BambooCore
import BambooKit
import SwiftUI

struct ElasticTabView: View {
    @Bindable var session: ElasticTabSession
    let tabID: UUID
    @Environment(\.theme) private var theme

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
                IndexList(session: session).frame(width: 220)
                BambooRule(vertical: true)
                detail
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                BambooSegmented(label: "View", selection: $session.view,
                                segments: [("Documents", .documents), ("Mapping", .mapping), ("Request", .request)])
                if session.view != .request, let index = session.index {
                    Text(index).fontWeight(.semibold).lineLimit(1)
                }
                Spacer()
                Button { Task { await session.refresh() } } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.bambooIcon)
                    .shortcut(.refresh)
                    .help("Refresh (\(Shortcuts.shared.label(.refresh)))")
                    .accessibilityLabel("Refresh")
            }
            if session.closedForInactivity {
                ReconnectedStrip { session.closedForInactivity = false }
            }
            if let error = session.errorMessage {
                ErrorStrip(text: error) { session.errorMessage = nil }
            }
            Group {
                if session.view == .request {
                    RequestView(session: session, tabID: tabID)
                } else if session.index == nil {
                    EmptyArt(title: "No index chosen", message: "Choose an index, or open Request.") {}
                } else if session.view == .mapping {
                    mapping
                } else {
                    DocumentsView(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
    }

    private var mapping: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(session.fields, id: \.name) { field in
                    HStack {
                        Text(field.name).textSelection(.enabled)
                        Spacer()
                        Text(field.kind).foregroundStyle(.secondary)
                    }
                    .font(.system(.body, design: .monospaced))
                    .padding(.vertical, 4)
                    BambooRule()
                }
                if session.fields.isEmpty { Text("No mapped fields").foregroundStyle(.secondary).padding() }
            }
        }
    }
}

struct IndexList: View {
    @Bindable var session: ElasticTabSession
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                dot(session.health)
                Text("Cluster \(session.health ?? "unknown")").foregroundStyle(.secondary)
                Spacer()
            }
            TextField("Filter indices…", text: $session.indexFilter).bambooField()
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(session.shownIndices, id: \.name) { row($0) }
                    if session.shownIndices.isEmpty { Text("No indices").foregroundStyle(.secondary).padding() }
                }
            }
            Toggle("System indices", isOn: $session.showsSystem).toggleStyle(.switch).controlSize(.mini)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    /// Named for those who cannot tell the colours apart.
    private func dot(_ health: String?) -> some View {
        let color: Color = switch health {
        case "green": .green
        case "yellow": .yellow
        case "red": .red
        default: .gray
        }
        return Circle().fill(color).frame(width: 8, height: 8).accessibilityLabel(health ?? "unknown")
    }

    private func row(_ index: EsIndex) -> some View {
        let selected = session.index == index.name
        let size = ByteCountFormatter.string(fromByteCount: Int64(clamping: index.bytes), countStyle: .binary)
        return Button {
            if session.view == .request { session.view = .documents }
            Task { await session.select(index: index.name) }
        } label: {
            HStack(spacing: 6) {
                dot(index.health)
                VStack(alignment: .leading, spacing: 0) {
                    Text(index.name)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(Color(selected ? theme.accent : theme.text))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text("\(index.docs) docs · \(size)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Color(theme.field, selected ? 1 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("\(index.name): \(index.health)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
