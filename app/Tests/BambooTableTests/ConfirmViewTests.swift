import AppKit
import BambooCore
@testable import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

@MainActor private func gridTable(in view: NSView) -> GridTableView? {
    if let table = view as? GridTableView { return table }
    for child in view.subviews { if let table = gridTable(in: child) { return table } }
    return nil
}

@MainActor private func click(_ window: NSWindow, _ x: CGFloat, _ y: CGFloat) throws {
    for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        window.sendEvent(try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)))
    }
    settle()
}

/// Leaves a picture of the view when BAMBOO_PICTURES names a folder.
@MainActor private func picture(_ view: NSView, _ name: String) throws {
    guard let folder = ProcessInfo.processInfo.environment["BAMBOO_PICTURES"] else { return }
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    try bitmap.representation(using: .png, properties: [:])?.write(to: URL(filePath: folder).appending(path: name + ".png"))
}

@MainActor private func emptyModel() -> AppModel {
    let url = FileManager.default.temporaryDirectory.appending(path: "confirm-\(UUID().uuidString).json")
    return AppModel(store: WorkspaceStore(url: url), secrets: InMemorySecretStore())
}

/// The Delete key, on a group that asks for nothing, against the container of `scripts/test-db.sh`.
@Test(.enabled(if: ProcessInfo.processInfo.environment["BAMBOO_LIVE_DB"] != nil))
@MainActor func theDeleteKeyAsksTwice() async throws {
    let config = MariaConfig(host: "127.0.0.1", port: 33306, user: "root", password: "bamboo-test-pw",
                             database: nil, tls: false, tunnel: nil)
    let admin = try await RustMaria.connect(config)
    for sql in ["DROP DATABASE IF EXISTS bamboo_keys", "CREATE DATABASE bamboo_keys",
                "CREATE TABLE bamboo_keys.t (id INT PRIMARY KEY)", "INSERT INTO bamboo_keys.t VALUES (1), (2), (3)"] {
        _ = try await admin.run(sql, access: .readWrite)
    }
    func left() async throws -> Int {
        try await admin.run("SELECT id FROM bamboo_keys.t", access: .readOnly).rows.count
    }
    let session = TabSession(config: config, connector: RustMaria.connect,
                             levels: { ConfirmationLevels(reads: .none, changes: .none) })
    session.restore(database: "bamboo_keys", table: "t", mode: .content)
    await session.connect()
    let host = NSHostingView(rootView: EditableGrid(session: session, result: try #require(session.content),
                                                    applies: .constant(false)).environment(emptyModel()))
    // A window has to be on screen to open a sheet: this one is, beyond the edge of every display.
    let window = NSWindow(contentRect: NSRect(x: -9000, y: -9000, width: 640, height: 400), styleMask: [.borderless],
                          backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentView = host
    window.orderBack(nil)
    defer { window.close() }
    settle()
    let table = try #require(gridTable(in: host))

    func pressDelete() throws -> NSWindow {
        table.selectRowIndexes([2], byExtendingSelection: false)
        table.keyDown(with: try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "\u{7F}", charactersIgnoringModifiers: "\u{7F}", isARepeat: false, keyCode: 51)))
        settle()
        return try #require(window.attachedSheet)
    }
    var sheet = try pressDelete()
    try picture(try #require(sheet.contentView), "delete-1")
    #expect(try drawnText(in: sheet.contentView!).joined(separator: " ").contains("Delete 1 row?"))
    // Where Delete is, twice: the second click lands on Cancel.
    try click(sheet, 475, 29)
    try picture(try #require(sheet.contentView), "delete-2")
    #expect(try drawnText(in: sheet.contentView!).joined(separator: " ").contains("Really delete 1 row from bamboo_keys.t?"))
    #expect(try await left() == 3)
    try click(sheet, 475, 29)
    for _ in 0..<40 where window.attachedSheet != nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(window.attachedSheet == nil)
    #expect(try await left() == 3)

    sheet = try pressDelete()
    try click(sheet, 475, 29)
    try click(sheet, 45, 29)
    for _ in 0..<60 { if try await left() == 2 { break }; try await Task.sleep(for: .milliseconds(50)) }
    #expect(try await left() == 2)

    await session.close()
    _ = try await admin.run("DROP DATABASE bamboo_keys", access: .readWrite)
    await admin.close()
}

@Test @MainActor func settingsSayWhatTheyDo() throws {
    let model = emptyModel()
    let group = ConnectionGroup(name: "Production", colorHex: "#D9534F")
    for (name, view, expected) in [
        ("settings", AnyView(SettingsView()), ["Close idle connections after"]),
        ("group", AnyView(GroupSettingsSheet(group: group)), ["Ask before running", "Claude"]),
    ] {
        let host = NSHostingView(rootView: view.environment(model))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.contentView = host
        settle()
        try picture(host, name)
        let text = try drawnText(in: host).joined(separator: " ")
        for part in expected { #expect(text.contains(part), "\(part) in: \(text)") }
    }
}
