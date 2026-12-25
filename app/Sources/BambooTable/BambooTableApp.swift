import AppKit
import BambooKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model: AppModel = {
        let override = ProcessInfo.processInfo.environment["BAMBOO_WORKSPACE"]
        let url = override.map { URL(fileURLWithPath: $0) } ?? WorkspaceStore.defaultURL
        return AppModel(store: WorkspaceStore(url: url), secrets: VaultSecretStore(
            url: url.deletingLastPathComponent().appending(path: "passwords.vault"), legacy: KeychainSecretStore()))
    }()

    @MainActor lazy var ui = UIState()
    @MainActor lazy var actions = TabActions(model: model, ui: ui)

    /// `BAMBOO_APPEARANCE=dark|light` overrides the system, to look at both.
    @MainActor func applicationDidFinishLaunching(_ notification: Notification) {
        switch ProcessInfo.processInfo.environment["BAMBOO_APPEARANCE"] {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: break
        }
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [actions] event in actions.takes(event) ? nil : event }
        Task {
            while true {
                try? await Task.sleep(for: .seconds(15))
                model.closeIdle()
            }
        }
    }

    @MainActor func applicationWillTerminate(_ notification: Notification) { model.flush() }
    // With unwritten changes the app stays, so that closing the window loses nothing.
    @MainActor func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !model.hasPendingChanges
    }

    @MainActor func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.hasPendingChanges, !asks("Quit and lose unwritten changes?",
                                          "Some rows were edited but not written to the database.") { return .terminateCancel }
        if model.isWriting, !asks("A change is still being written. Quit anyway?",
                                  "It may or may not reach the database.") { return .terminateCancel }
        Task {
            await model.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @MainActor private func asks(_ question: String, _ why: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = question
        alert.informativeText = why
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Quit").hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}

@main
struct BambooTableApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window("BambooTable", id: "main") {
            MainView()
                .environment(delegate.model)
                .environment(delegate.ui)
                .frame(minWidth: 760, minHeight: 480)
        }
        .windowStyle(.hiddenTitleBar)
        .commands { TabCommands(actions: delegate.actions) }

        Settings { SettingsView() }
    }
}
