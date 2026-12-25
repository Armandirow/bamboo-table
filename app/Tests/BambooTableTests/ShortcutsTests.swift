import AppKit
import SwiftUI
import Testing
@testable import BambooTable

private func press(_ characters: String, _ flags: NSEvent.ModifierFlags, code: UInt16 = 0) -> NSEvent {
    NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil,
                     characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
}

@Test @MainActor func shortcutsAreChangedKeptAndReset() throws {
    let name = "shortcuts-\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    let shortcuts = Shortcuts(defaults: defaults)
    #expect(shortcuts.label(.leftPanel) == "⌘B" && shortcuts.label(.rightPanel) == "⇧⌘B")
    #expect(shortcuts.set(KeyCombo("b"), for: .rightPanel)?.contains("left panel") == true)
    #expect(shortcuts.set(KeyCombo("c"), for: .rightPanel) != nil, "⌘C stays Copy")
    #expect(shortcuts.set(KeyCombo("e", command: false), for: .rightPanel) != nil)
    #expect(shortcuts.label(.rightPanel) == "⇧⌘B")

    #expect(shortcuts.set(KeyCombo("e", option: true), for: .leftPanel) == nil)
    #expect(Shortcuts(defaults: defaults).label(.leftPanel) == "⌥⌘E")
    // The keys it left are free, and then it cannot take them back.
    #expect(shortcuts.set(KeyCombo("b"), for: .refresh) == nil)
    #expect(shortcuts.reset(.leftPanel)?.contains("Refresh") == true)
    shortcuts.resetAll()
    #expect(shortcuts.label(.leftPanel) == "⌘B" && !Shortcuts(defaults: defaults).hasChanges)
}

@Test @MainActor func standardShortcutsAreAllowedAndDistinct() {
    #expect(Set(ShortcutAction.allCases.map(\.standard)).count == ShortcutAction.allCases.count)
    for action in ShortcutAction.allCases { #expect(action.standard.problem == nil, "\(action)") }
}

@Test func keysAreReadByCharacter() {
    #expect(KeyCombo(press("B", [.command, .shift])) == KeyCombo("b", shift: true))
    #expect(KeyCombo(press("\r", .command)) == KeyCombo("\r"))
    #expect(KeyCombo(press("\u{F702}", .command)) == nil, "an arrow")
}

/// Through the window, as its own title bar lies over the view.
@Test @MainActor func doubleClickOnTheTitleBarFillsTheScreenThenGoesBack() throws {
    let key = NSWindow.sizeBeforeKey, kept = UserDefaults.standard.string(forKey: key)
    defer { UserDefaults.standard.set(kept, forKey: key) }
    let screen = try #require(NSScreen.main)
    let start = NSRect(x: screen.visibleFrame.minX + 60, y: screen.visibleFrame.minY + 60, width: 500, height: 300)
    let window = NSWindow(contentRect: start, styleMask: [.titled, .resizable, .closable, .fullSizeContentView], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.contentView = NSHostingView(rootView: VStack(spacing: 0) {
        HStack { Text("bamboo").allowsHitTesting(false); Spacer() }.frame(height: 38).background(TitleBarArea())
        Color.gray
    }.ignoresSafeArea())
    window.setFrame(start, display: true)
    settle()
    func doubleClick() throws {
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 250, y: window.frame.height - 15),
                                                    modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                    eventNumber: 0, clickCount: 2, pressure: 1))
        func area(_ view: NSView?) -> TitleBarView? { view as? TitleBarView ?? view?.subviews.lazy.compactMap(area).first }
        #expect(try #require(area(window.contentView)).takes(event))
        settle()
    }
    try doubleClick()
    #expect(window.frame == screen.visibleFrame)
    try doubleClick()
    #expect(window.frame == start)
}

@Test @MainActor func claudeSharesTheRightPanel() {
    let ui = UIState()
    let kept = ui.showsRight
    defer { ui.showsRight = kept }
    ui.showsRight = false
    ui.toggleClaude()
    #expect(ui.showsRight && ui.showsClaude)
    ui.showsClaude = false
    ui.toggleClaude()
    #expect(ui.showsRight && ui.showsClaude)
    ui.toggleClaude()
    #expect(!ui.showsRight)
}
