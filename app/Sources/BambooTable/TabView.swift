import BambooKit
import SwiftUI

struct TabContentView: View {
    let tab: WorkspaceTab
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui

    var body: some View {
        content.environment(\.rowContext, ui.rowContext(tab, in: model))
    }

    @ViewBuilder private var content: some View {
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
        } else if let session = model.clickHouseSession(for: tab.id) {
            ClickHouseTabView(session: session, tabID: tab.id)
                .id(ObjectIdentifier(session))
                .task(id: ObjectIdentifier(session)) { await session.connect() }
        }
    }
}

extension UIState {
    func rowContext(_ tab: WorkspaceTab, in model: AppModel) -> RowContext {
        RowContext(hints: model.workspace.connection(tab.connectionID)?.hints ?? DataHints(),
                   openRows: { model.openRows(connection: $0, table: $1.table, column: $1.key, value: $2) },
                   trace: { self.trace($0, in: model) })
    }
}

extension AppModel {
    /// Redis and Elasticsearch tabs have neither rows nor Claude.
    var hasRightPanel: Bool {
        guard let tab = workspace.activeTab, let engine = workspace.connection(tab.connectionID)?.engine else { return false }
        return engine == .mariadb || engine == .clickhouse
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
