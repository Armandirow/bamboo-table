import BambooKit
import SwiftUI

struct TabContentView: View {
    let tab: WorkspaceTab
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    var body: some View {
        if let session = model.session(for: tab.id) {
            MariaTabView(session: session, tabID: tab.id)
                .id(ObjectIdentifier(session))
                .task(id: ObjectIdentifier(session)) { await session.connect() }
        } else if let session = model.redisSession(for: tab.id) {
            RedisTabView(session: session)
                .id(ObjectIdentifier(session))
                .task(id: ObjectIdentifier(session)) { await session.connect() }
        } else if let session = model.elasticSession(for: tab.id) {
            ElasticTabView(session: session, tabID: tab.id)
                .id(ObjectIdentifier(session))
                .task(id: ObjectIdentifier(session)) { await session.connect() }
        } else {
            scratchpad
        }
    }

    /// Engines without support yet keep a plain text area.
    private var scratchpad: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let connection = model.workspace.connection(tab.connectionID) {
                HStack {
                    EngineBadge(engine: connection.engine)
                    Text(connection.name).fontWeight(.semibold)
                    Text("Queries arrive with \(connection.engine.displayName) support.")
                        .foregroundStyle(.secondary)
                }
            }
            TextEditor(text: Binding(
                get: { model.workspace.tabs.first { $0.id == tab.id }?.text ?? "" },
                set: { model.setText($0, tab: tab.id) }
            ))
            .font(.system(.body, design: .monospaced))
            .autocorrectionDisabled()
            .scrollContentBackground(.hidden)
            .padding(8)
            .background(Color(theme.field), in: .rect(cornerRadius: 8))
        }
        .padding(10)
    }
}

extension Engine {
    var displayName: String {
        switch self {
        case .mariadb: "MariaDB"
        case .clickhouse: "ClickHouse"
        case .redis: "Redis"
        case .elasticsearch: "Elasticsearch"
        }
    }
}
