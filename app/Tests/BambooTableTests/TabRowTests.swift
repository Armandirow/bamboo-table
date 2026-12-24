import AppKit
@testable import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

/// The dot appears without anything else in the row changing.
@Test @MainActor func aConnectedTabShowsADot() async throws {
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

    func greenPixels(_ name: String) throws -> Int {
        settle()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] {
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
        }
        var count = 0
        // The trailing side only: the engine badge and the outline have colours of their own.
        for x in bitmap.pixelsWide * 3 / 4 ..< bitmap.pixelsWide * 19 / 20 {
            for y in bitmap.pixelsHigh / 4 ..< bitmap.pixelsHigh * 3 / 4 {
                guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.alphaComponent > 0.5, c.greenComponent > c.redComponent + 0.2, c.greenComponent > c.blueComponent + 0.2 { count += 1 }
            }
        }
        return count
    }
    #expect(try greenPixels("dot-off") == 0)
    model.connectedTabs = [tabID]
    #expect(try greenPixels("dot-on") > 10)
    model.connectedTabs = []
    #expect(try greenPixels("dot-off-again") == 0)
}
