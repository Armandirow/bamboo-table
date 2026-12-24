import AppKit
import BambooKit
import SwiftUI

/// A menu of its own, so that its ⌘W comes before the window's Close.
struct TabCommands: Commands {
    let model: AppModel
    let ui: UIState
    @AppStorage(showsRowKey) private var showsRow = true

    var body: some Commands {
        CommandMenu("Tab") {
            Button("Jump to…") { ui.showsQuickJump.toggle() }
                .keyboardShortcut("k")
                .disabled(ui.sheet != nil)
            Button("Claude") { ui.showsClaude.toggle() }
                .keyboardShortcut("j")
                .disabled(ui.sheet != nil)
            Button("Trace an id…") { ui.trace("", in: model) }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(ui.sheet != nil || model.workspace.activeTab == nil)
            Toggle("Row details", isOn: $showsRow)
                .keyboardShortcut("i", modifiers: [.command, .shift])
                .disabled(ui.sheet != nil)
            Button("New tab") {
                guard let id = model.workspace.activeTab?.connectionID else { return }
                model.mutate { _ = $0.openTab(id) }
            }
            .keyboardShortcut("t")
            .disabled(ui.sheet != nil || model.workspace.activeTab == nil)
            Button("Close tab") {
                if ui.sheet == nil, let id = model.workspace.activeTabID, NSApp.keyWindow?.identifier?.rawValue.hasPrefix("main") == true {
                    model.requestClose(id)
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")
            Button("Reopen closed tab") { model.mutate { $0.reopenClosedTab() } }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(ui.sheet != nil || !model.workspace.canReopenTab)
            Divider()
            ForEach(Array(model.workspace.groups.prefix(9).enumerated()), id: \.element.id) { index, group in
                Button(group.name) { model.mutate { $0.jump(to: .group(group.id)) } }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")))
                    .disabled(ui.sheet != nil)
            }
        }
    }
}
