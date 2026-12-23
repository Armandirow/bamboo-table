import BambooKit
import Observation

enum SheetRoute: Identifiable {
    case groupSettings(ConnectionGroup)
    case connection(ConnectionDraft, isNew: Bool)

    var id: String {
        switch self {
        case .groupSettings(let group): "group-\(group.id)"
        case .connection(let draft, _): "connection-\(draft.groupID)"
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
}
