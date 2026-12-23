import BambooKit
import SwiftUI

struct TabContentView: View {
    let tab: WorkspaceTab
    @Environment(AppModel.self) private var model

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
        } else if let session = model.clickHouseSession(for: tab.id) {
            ClickHouseTabView(session: session, tabID: tab.id)
                .id(ObjectIdentifier(session))
                .task(id: ObjectIdentifier(session)) { await session.connect() }
        }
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
