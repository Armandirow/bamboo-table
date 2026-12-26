import BambooKit
import Foundation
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
    /// The panels stay as they were left.
    var showsLeft = shown("showsLeftPanel") { didSet { UserDefaults.standard.set(showsLeft, forKey: "showsLeftPanel") } }
    var showsRight = shown("showsRightPanel") { didSet { UserDefaults.standard.set(showsRight, forKey: "showsRightPanel") } }
    /// What the row is linked to, beside its fields.
    var showsLinks = shown("showsLinkedItems", otherwise: false) { didSet { UserDefaults.standard.set(showsLinks, forKey: "showsLinkedItems") } }
    /// The right panel has two columns.
    var isRightWide: Bool { showsLinks && !showsClaude && row?.fields.isEmpty == false }
    /// The right panel is on Claude, not on the row.
    var showsClaude = false
    /// Claude was asked for by the user, so its field takes the keyboard. Not so when it only comes into view.
    @ObservationIgnored var typesToClaude = false
    var row: ShownRow?

    private static func shown(_ key: String, otherwise standard: Bool = true) -> Bool {
        UserDefaults.standard.object(forKey: key) as? Bool ?? standard
    }

    /// Opens the right panel on Claude, or closes it when it is there already.
    func toggleClaude() {
        showsRight = !(showsRight && showsClaude)
        typesToClaude = showsRight
        showsClaude = true
    }

    /// Opens Trace on the active tab's group, searching for a value if there is one.
    func trace(_ value: String, in model: AppModel) {
        guard let group = model.workspace.activeGroup else { return }
        sheet = .trace(model.startTrace(group: group.id), group, value)
    }
}
