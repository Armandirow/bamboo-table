import BambooKit
import SwiftUI

struct TabContentView: View {
    let tab: WorkspaceTab
    @Environment(AppModel.self) private var model

    var body: some View {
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
            .background(.background, in: .rect(cornerRadius: 8))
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
