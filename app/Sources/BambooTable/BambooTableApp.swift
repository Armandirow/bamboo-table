import AppKit
import BambooKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    @MainActor lazy var model: AppModel = {
        let override = ProcessInfo.processInfo.environment["BAMBOO_WORKSPACE"]
        let url = override.map { URL(fileURLWithPath: $0) } ?? WorkspaceStore.defaultURL
        return AppModel(store: WorkspaceStore(url: url), secrets: KeychainSecretStore())
    }()

    @MainActor func applicationWillTerminate(_ notification: Notification) { model.flush() }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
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
