import AppKit
import BambooKit
import SwiftUI
import Testing
@testable import BambooTable

/// The editor in a window that is never shown, typed into the way the keyboard does.
@MainActor private final class Harness {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 500, height: 200), styleMask: [.titled],
                          backing: .buffered, defer: false)
    let coordinator: SQLEditor.Coordinator
    let view: CodeTextView
    var text = ""

    init() {
        let schema = SQLSchema(tables: ["customers"], columns: ["customers": ["id", "email"]])
        coordinator = SQLEditor.Coordinator(SQLEditor(
            text: .constant(""), selection: .constant(NSRange()), insertion: .constant(nil), schema: schema))
        let scroll = SQLEditor.makeScrollView(coordinator)
        view = scroll.documentView as! CodeTextView
        scroll.frame = window.contentLayoutRect
        window.contentView!.addSubview(scroll)
        window.makeFirstResponder(view)
    }

    func type(_ text: String) {
        for character in text { view.insertText(String(character), replacementRange: view.selectedRange()) }
    }
    func press(_ command: Selector) { view.doCommand(by: command) }
    var offered: [String] { coordinator.popup.items.map(\.label) }
}

@Test @MainActor func typingOffersAndTabAccepts() {
    let editor = Harness()
    editor.type("SELECT * FROM cust")
    #expect(editor.offered == ["customers"])
    editor.press(#selector(NSResponder.insertTab(_:)))
    #expect(editor.view.string == "SELECT * FROM customers")
    #expect(editor.offered.isEmpty)
}

@Test @MainActor func escapeClosesAndTheNextEnterIsANewLine() {
    let editor = Harness()
    editor.type("SELECT * FROM cust")
    editor.press(#selector(NSResponder.cancelOperation(_:)))
    #expect(editor.offered.isEmpty)
    editor.press(#selector(NSResponder.insertNewline(_:)))
    #expect(editor.view.string == "SELECT * FROM cust\n")
}

@Test @MainActor func forcingOffersAgainAfterEscape() {
    let editor = Harness()
    editor.type("SELECT * FROM c")
    #expect(editor.offered.isEmpty)
    editor.coordinator.offer(in: editor.view, forced: true)
    #expect(editor.offered.contains("customers"))
}

@Test @MainActor func movingTheCursorOrPastingClosesTheList() {
    let editor = Harness()
    editor.type("SELECT * FROM cust")
    editor.view.setSelectedRange(NSRange(location: 0, length: 0))
    #expect(editor.offered.isEmpty)
    editor.view.setSelectedRange(NSRange(location: 18, length: 0))
    editor.view.insertText(" pasted words", replacementRange: editor.view.selectedRange())
    #expect(editor.offered.isEmpty)
}

@Test @MainActor func deletingKeepsAnOpenListCurrent() {
    let editor = Harness()
    editor.type("SELECT * FROM cust")
    editor.view.deleteBackward(nil)
    #expect(editor.offered == ["customers"])
}

@Test @MainActor func keywordsAreColoured() {
    let editor = Harness()
    editor.type("SELECT 1")
    let storage = editor.view.textStorage!
    let first = storage.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
    let space = storage.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor
    #expect(first != space)
}

/// Shortcuts of buttons never reach the editor, and clicking them leaves it focused.
@Test @MainActor func shortcutsAndClicksElsewhereCloseTheList() throws {
    let editor = Harness()
    editor.type("SELECT * FROM cust")
    let run = try #require(NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: editor.window.windowNumber,
        context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    NSApplication.shared.sendEvent(run)
    #expect(editor.offered.isEmpty)

    editor.type("\nSELECT * FROM cust")
    #expect(editor.offered == ["customers"])
    let click = try #require(NSEvent.mouseEvent(
        with: .leftMouseDown, location: NSPoint(x: 1, y: 1), modifierFlags: [], timestamp: 0,
        windowNumber: editor.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    NSApplication.shared.sendEvent(click)
    #expect(editor.offered.isEmpty)
}
