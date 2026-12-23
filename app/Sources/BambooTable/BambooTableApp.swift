import AppKit
import BambooKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model: AppModel = {
        let override = ProcessInfo.processInfo.environment["BAMBOO_WORKSPACE"]
        let url = override.map { URL(fileURLWithPath: $0) } ?? WorkspaceStore.defaultURL
        return AppModel(store: WorkspaceStore(url: url), secrets: KeychainSecretStore())
    }()

    /// `BAMBOO_APPEARANCE=dark|light` overrides the system, to look at both.
    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        switch ProcessInfo.processInfo.environment["BAMBOO_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) { model.flush() }
    // With unwritten changes the app stays, so that closing the window loses nothing.
    @MainActor func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !model.hasPendingChanges
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard model.hasPendingChanges else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit and lose unwritten changes?"
        alert.informativeText = "Some rows were edited but not written to the database."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn ? .terminateNow : .terminateCancel
    }
}

@main
struct BambooTableApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate
    @State private var ui = UIState()

    var body: some Scene {
        Window("BambooTable", id: "main") {
            MainView()
                .environment(delegate.model)
                .environment(ui)
                .frame(minWidth: 760, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { TabCommands(model: delegate.model, ui: ui) }
    }
}
