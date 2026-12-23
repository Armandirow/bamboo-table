import AppKit
import BambooKit
import SwiftUI
import Testing
import Vision
@testable import BambooTable

/// The text drawn in a view, read back from its pixels.
@MainActor private func drawnText(in view: NSView) throws -> [String] {
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let request = VNRecognizeTextRequest()
    try VNImageRequestHandler(cgImage: try #require(bitmap.cgImage)).perform([request])
    return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
}

@MainActor private func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.3)) }

@MainActor private func textField(in view: NSView) -> NSTextField? {
    if let field = view as? NSTextField { return field }
    for child in view.subviews { if let field = textField(in: child) { return field } }
    return nil
}

@Test @MainActor func filteringDrawsTheRowsThatMatch() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: "quickjump-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let model = AppModel(store: WorkspaceStore(url: url), secrets: InMemorySecretStore())
    for name in ["Alpha", "Bravo", "Zulu"] {
        model.mutate { _ = $0.addGroup(name: name, colorHex: "#6FB35A") }
    }

    let host = NSHostingView(rootView: QuickJumpView().environment(model).environment(UIState()))
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 320), styleMask: [.titled],
                          backing: .buffered, defer: false)
    window.contentView = host
    settle()
    #expect(try drawnText(in: host).contains("Alpha"))

    let field = try #require(textField(in: host))
    window.makeFirstResponder(field)
    let editor = try #require(field.currentEditor() as? NSTextView)
    editor.insertText("zu", replacementRange: editor.selectedRange())
    settle()

    let shown = try drawnText(in: host)
    #expect(shown.contains("Zulu"))
    #expect(!shown.contains("Alpha"))
}
