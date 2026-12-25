import AppKit
import Observation
import SwiftUI

/// What a key combination can be chosen for.
enum ShortcutAction: String, CaseIterable, Identifiable {
    case leftPanel, rightPanel, claude, quickJump, trace, newTab, closeTab, reopenTab, refresh, run, bookmark, complete, stop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leftPanel: "Show or hide the left panel"
        case .rightPanel: "Show or hide the right panel"
        case .claude: "Claude"
        case .quickJump: "Jump to…"
        case .trace: "Trace an id"
        case .newTab: "New tab"
        case .closeTab: "Close tab"
        case .reopenTab: "Reopen closed tab"
        case .refresh: "Refresh"
        case .run: "Run the query, or apply changes"
        case .bookmark: "Bookmark the query"
        case .complete: "Suggest names in the editor"
        case .stop: "Kill the running query"
        }
    }

    var standard: KeyCombo {
        switch self {
        case .leftPanel: KeyCombo("b")
        case .rightPanel: KeyCombo("b", shift: true)
        case .claude: KeyCombo("j")
        case .quickJump: KeyCombo("k")
        case .trace: KeyCombo("f", shift: true)
        case .newTab: KeyCombo("t")
        case .closeTab: KeyCombo("w")
        case .reopenTab: KeyCombo("t", shift: true)
        case .refresh: KeyCombo("r")
        case .run: KeyCombo("\r")
        case .bookmark: KeyCombo("d")
        case .complete: KeyCombo("i")
        case .stop: KeyCombo(".")
        }
    }
}

struct KeyCombo: Codable, Hashable {
    /// The character of the key, in lower case, for keyboards that are not QWERTY.
    var key: String
    var command = true
    var shift = false
    var option = false
    var control = false

    init(_ key: String, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    /// Nil for keys that write nothing, such as the arrows.
    init?(_ event: NSEvent) {
        guard let typed = event.charactersIgnoringModifiers?.lowercased(), typed.count == 1,
              let scalar = typed.unicodeScalars.first, !(0xF700...0xF8FF).contains(scalar.value) else { return nil }
        // Enter on the number pad counts as Return.
        let key = typed == "\u{3}" ? "\r" : typed
        guard key == "\r" || scalar.value > 0x20 && scalar.value != 0x7F else { return nil }
        let flags = event.modifierFlags
        self.init(key, command: flags.contains(.command), shift: flags.contains(.shift),
                  option: flags.contains(.option), control: flags.contains(.control))
    }

    var label: String {
        (control ? "⌃" : "") + (option ? "⌥" : "") + (shift ? "⇧" : "") + (command ? "⌘" : "")
            + (key == "\r" ? "↩" : key.uppercased())
    }

    var modifiers: EventModifiers {
        var all: EventModifiers = []
        if command { all.insert(.command) }
        if shift { all.insert(.shift) }
        if option { all.insert(.option) }
        if control { all.insert(.control) }
        return all
    }

    /// Why this cannot be a shortcut, whatever else is set.
    var problem: String? {
        if !command, !control { return "Use ⌘ or ⌃ with a key." }
        // Which character ⇧ gives with the other keys depends on the keyboard.
        if shift, key != "\r", key.first?.isLetter != true { return "⇧ only works with a letter or ↩." }
        let fixed = ["q", "h", "m", "c", "v", "x", "a", "z", ",", "`", "[", "]"].map { KeyCombo($0) }
            + (1...9).map { KeyCombo("\($0)") }
            + [KeyCombo("z", shift: true), KeyCombo("h", option: true), KeyCombo("f", command: true, control: true)]
        return fixed.contains(self) ? "\(label) always does something else." : nil
    }
}

/// The key combinations in use: the standard ones, and those the user changed.
@MainActor @Observable
final class Shortcuts {
    static let shared = Shortcuts()
    static let key = "shortcuts"

    private var changed: [String: KeyCombo]
    /// New keys are being chosen, so that none does what it is set for.
    @ObservationIgnored var isRecording = false
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        changed = defaults.data(forKey: Self.key).flatMap { try? JSONDecoder().decode([String: KeyCombo].self, from: $0) } ?? [:]
    }

    var hasChanges: Bool { !changed.isEmpty }

    subscript(action: ShortcutAction) -> KeyCombo { changed[action.rawValue] ?? action.standard }

    func label(_ action: ShortcutAction) -> String { self[action].label }

    func isChanged(_ action: ShortcutAction) -> Bool { changed[action.rawValue] != nil }

    /// Returns why it was refused, or nil once it is set.
    func set(_ combo: KeyCombo, for action: ShortcutAction) -> String? {
        if let problem = combo.problem { return problem }
        if let other = ShortcutAction.allCases.first(where: { $0 != action && self[$0] == combo }) {
            return "\(combo.label) is already used for “\(other.title)”."
        }
        changed[action.rawValue] = combo == action.standard ? nil : combo
        save()
        return nil
    }

    func reset(_ action: ShortcutAction) -> String? { set(action.standard, for: action) }

    func resetAll() {
        changed = [:]
        save()
    }

    func keyboardShortcut(_ action: ShortcutAction) -> KeyboardShortcut {
        let combo = self[action]
        let key = combo.key == "\r" ? KeyEquivalent.return : KeyEquivalent(Character(combo.key))
        // A key the user pressed is on their keyboard already, and must not be moved to another.
        return KeyboardShortcut(key, modifiers: combo.modifiers, localization: isChanged(action) ? .custom : .automatic)
    }

    private func save() {
        defaults.set(try? JSONEncoder().encode(changed), forKey: Self.key)
        // SwiftUI gives a menu its new keys only when it opens; until then the old ones would still work.
        Task {
            for item in NSApp?.mainMenu?.items ?? [] {
                if let menu = item.submenu { menu.delegate?.menuNeedsUpdate?(menu) }
            }
        }
    }
}

extension View {
    /// The key combination chosen for an action.
    @MainActor func shortcut(_ action: ShortcutAction) -> some View {
        keyboardShortcut(Shortcuts.shared.keyboardShortcut(action))
    }
}

/// Every action with its keys. A click on the keys waits for new ones.
struct ShortcutsPane: View {
    var shortcuts = Shortcuts.shared
    @State private var recording: ShortcutAction?
    @State private var problem: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(ShortcutAction.allCases) { action in
                HStack {
                    Text(action.title)
                    Spacer()
                    if shortcuts.isChanged(action) {
                        Button("Reset", systemImage: "arrow.uturn.backward") {
                            stop()
                            problem = shortcuts.reset(action)
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .help("Back to \(action.standard.label)")
                    }
                    Button { recording == action ? stop() : record(action) } label: {
                        Text(recording == action ? "Press keys…" : shortcuts.label(action)).frame(width: 90)
                    }
                    .accessibilityLabel("\(action.title): \(shortcuts.label(action))")
                }
            }
            HStack {
                Text(problem ?? "Click a shortcut, then press the new keys. Esc cancels.")
                    .foregroundStyle(problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                Spacer()
                Button("Reset all") {
                    stop()
                    shortcuts.resetAll()
                }
                .disabled(!shortcuts.hasChanges)
            }
            .font(.callout)
            .padding(.top, 4)
        }
        .onDisappear(perform: stop)
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func record(_ action: ShortcutAction) {
        stop()
        recording = action
        shortcuts.isRecording = true
        // Before the menus, so that keys already in use can be pressed.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53 {
                stop()
            } else if let combo = KeyCombo(event) {
                problem = shortcuts.set(combo, for: action)
                if problem == nil { stop() }
            } else {
                problem = "This key cannot be used."
            }
            return nil
        }
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = nil
        shortcuts.isRecording = false
        problem = nil
    }
}
