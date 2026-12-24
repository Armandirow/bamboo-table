import BambooKit
import Observation

enum SheetRoute: Identifiable {
    case groupSettings(ConnectionGroup)
    case connection(ConnectionDraft, isNew: Bool)
    case trace(TraceSession, ConnectionGroup, String)

    var id: String {
        switch self {
        case .groupSettings(let group): "group-\(group.id)"
        case .connection(let draft, _): "connection-\(draft.groupID)"
        case .trace: "trace"
        }
    }
}

enum PendingDelete {
    case group(ConnectionGroup)
    case connection(Connection)
}

/// Which sheet or confirmation is showing.
@MainActor @Observable
final class UIState {
    var sheet: SheetRoute?
    var pendingDelete: PendingDelete?
    var showsQuickJump = false
    var showsClaude = false

    /// Opens Trace on the active tab's group, searching for a value if there is one.
    func trace(_ value: String, in model: AppModel) {
        guard let group = model.workspace.activeGroup else { return }
        sheet = .trace(model.startTrace(group: group.id), group, value)
    }
}
