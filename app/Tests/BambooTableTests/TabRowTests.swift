import AppKit
@testable import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

/// The dot follows the connection without anything else in the row changing.
@Test @MainActor func theDotFollowsTheConnection() async throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "dot-\(UUID().uuidString).json")
    let model = AppModel(store: WorkspaceStore(url: url), secrets: InMemorySecretStore())
    var tabID = UUID()
    let connection = model.firstConnectionDraft().groupID
    model.save(Connection(groupID: connection, name: "shop", engine: .redis, host: "h", port: 1), password: nil)
    model.mutate { tabID = $0.openTab($0.connections[0].id)! }
    let tab = try #require(model.workspace.tabs.first)
    let host = NSHostingView(rootView: TabRow(tab: tab, own: Theme(dark: true, accentHex: nil))
        .frame(width: 220, height: 32).environment(model).environment(UIState()))
    host.frame = NSRect(x: 0, y: 0, width: 220, height: 32)

    /// How much of the row's trailing side is green, red and grey: the engine badge and the outline have colours of their own.
    func dot(_ name: String) throws -> (green: Int, red: Int, grey: Int) {
        settle()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        var found = (green: 0, red: 0, grey: 0)
        // Stops short of the close button, which is grey.
        for x in bitmap.pixelsWide * 82 / 100 ..< bitmap.pixelsWide * 90 / 100 {
            for y in bitmap.pixelsHigh / 4 ..< bitmap.pixelsHigh * 3 / 4 {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.3 else { continue }
                let (r, g, b) = (c.redComponent, c.greenComponent, c.blueComponent)
                if g > r + 0.2, g > b + 0.2 { found.green += 1 }
                else if r > g + 0.2, r > b + 0.2 { found.red += 1 }
                else if r > 0.3, abs(r - g) < 0.1, abs(g - b) < 0.1 { found.grey += 1 }
            }
        }
        return found
    }
    let closed = try dot("dot-closed")
    #expect(closed.grey > 10 && closed.green == 0 && closed.red == 0)
    model.links[tabID] = .open
    let open = try dot("dot-open")
    #expect(open.green > 10 && open.red == 0)
    model.links[tabID] = .failed
    let failed = try dot("dot-failed")
    #expect(failed.red > 10 && failed.green == 0)
}
