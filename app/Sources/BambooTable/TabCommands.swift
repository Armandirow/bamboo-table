import AppKit
import BambooKit
import SwiftUI

/// What the Tab menu and its keys do.
@MainActor
struct TabActions {
    static let all: [ShortcutAction] = [.quickJump, .claude, .trace, .leftPanel, .rightPanel, .newTab, .closeTab, .reopenTab]
    let model: AppModel
    let ui: UIState

    func isEnabled(_ action: ShortcutAction) -> Bool {
        if action == .closeTab { return true }
        guard ui.sheet == nil else { return false }
        return switch action {
        case .trace, .newTab: model.workspace.activeTab != nil
        case .claude, .rightPanel: model.hasRightPanel
        case .reopenTab: model.workspace.canReopenTab
        default: true
        }
    }

    func perform(_ action: ShortcutAction) {
        switch action {
        case .quickJump: ui.showsQuickJump.toggle()
        case .claude: ui.toggleClaude()
        case .trace: ui.trace("", in: model)
        case .leftPanel: ui.showsLeft.toggle()
        case .rightPanel: ui.showsRight.toggle()
        case .newTab:
            guard let id = model.workspace.activeTab?.connectionID else { return }
            model.mutate { _ = $0.openTab(id) }
        case .closeTab:
            if ui.sheet == nil, let id = model.workspace.activeTabID, NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true {
                model.requestClose(id)
            } else {
                NSApp.keyWindow?.performClose(nil)
            }
        case .reopenTab: model.mutate { $0.reopenClosedTab() }
        case .refresh, .run, .bookmark, .complete, .stop: break // the tab's own buttons
        }
    }

    /// Takes the keys before the menu, which can be behind on what they are and what is enabled.
    func takes(_ event: NSEvent) -> Bool {
        let shortcuts = Shortcuts.shared
        guard !shortcuts.isRecording, NSApp.modalWindow == nil, event.window?.isSheet != true, event.window?.attachedSheet == nil,
              let combo = KeyCombo(event) else { return false }
        guard let action = Self.all.first(where: { shortcuts[$0] == combo }) else {
            // The menu would take ⌘B for ⇧⌘B when nothing else has it.
            var other = combo
            other.shift.toggle()
            return combo.problem == nil && !ShortcutAction.allCases.contains { shortcuts[$0] == combo }
                && Self.all.contains { shortcuts[$0] == other }
        }
        guard isEnabled(action) else { return false }
        if !event.isARepeat { perform(action) }
        return true
    }
}

/// A menu of its own, so that its ⌘W comes before the window's Close.
struct TabCommands: Commands {
    let actions: TabActions
    private var model: AppModel { actions.model }
    private var ui: UIState { actions.ui }

    var body: some Commands {
        CommandMenu("Tab") {
            item("Jump to…", .quickJump)
            item("Claude", .claude)
            item("Trace an id…", .trace)
            item(ui.showsLeft ? "Hide left panel" : "Show left panel", .leftPanel)
            item(ui.showsRight ? "Hide right panel" : "Show right panel", .rightPanel)
            item("New tab", .newTab)
            item("Close tab", .closeTab)
            item("Reopen closed tab", .reopenTab)
            Divider()
            ForEach(Array(model.workspace.groups.prefix(9).enumerated()), id: \.element.id) { index, group in
                Button(group.name) { model.mutate { $0.jump(to: .group(group.id)) } }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(ui.sheet != nil)
            }
        }
    }

    private func item(_ title: String, _ action: ShortcutAction) -> some View {
        Button(title) { actions.perform(action) }
            .shortcut(action)
            .disabled(!actions.isEnabled(action))
    }
}
