import AppKit
import BambooKit
import SwiftUI

/// A plain text view for code: nothing gets "corrected", quotes stay straight.
struct SQLEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var insertion: String?
    var schema = SQLSchema()
    var theme = Theme(dark: true, accentHex: nil)

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        context.coordinator.editor = themed(context)
        return Self.makeScrollView(context.coordinator)
    }

    private func themed(_ context: Context) -> SQLEditor {
        var copy = self
        copy.theme = context.environment.theme
        return copy
    }

    /// Apart from `makeNSView` so that tests can build the editor.
    @MainActor static func makeScrollView(_ coordinator: Coordinator) -> NSScrollView {
        let scroll = CodeTextView.scrollableTextView()
        guard let view = scroll.documentView as? CodeTextView else { return scroll }
        view.delegate = coordinator
        view.coordinator = coordinator
        view.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        view.isRichText = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.smartInsertDeleteEnabled = false
        view.textContainerInset = NSSize(width: 4, height: 6)
        let text = coordinator.editor.text
        view.string = text
        coordinator.paint(view)
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(coordinator, selector: #selector(Coordinator.scrolled),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = themed(context)
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text {
            context.coordinator.popup.close()
            view.string = text
        }
        context.coordinator.paint(view)
        // Later, as typing into the view changes state that SwiftUI is reading now.
        if insertion != nil {
            DispatchQueue.main.async { [coordinator = context.coordinator, weak view] in
                if let view { coordinator.insert(into: view) }
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: SQLEditor
        let popup = CompletionPopup()
        /// What the change under way is: a key typed, a character deleted, or neither.
        private var typed = false
        private var deleted = false
        private var changing = false

        init(_ editor: SQLEditor) { self.editor = editor }

        func paint(_ view: NSTextView) {
            let theme = editor.theme
            view.backgroundColor = NSColor(theme.field)
            view.textColor = NSColor(theme.text)
            view.insertionPointColor = NSColor(theme.accent)
            colour(view)
        }

        /// Attributes alone, so that undo knows nothing of it.
        private func colour(_ view: NSTextView) {
            guard let storage = view.textStorage, !view.hasMarkedText() else { return }
            storage.beginEditing()
            storage.addAttribute(.foregroundColor, value: NSColor(editor.theme.text),
                                 range: NSRange(location: 0, length: storage.length))
            for (range, style) in highlights(storage.string) where NSMaxRange(range) <= storage.length {
                storage.addAttribute(.foregroundColor, value: NSColor(editor.theme.color(style)), range: range)
            }
            storage.endEditing()
        }

        func offer(in view: NSTextView, forced: Bool) {
            let caret = view.selectedRange()
            guard caret.length == 0, !view.hasMarkedText(),
                  let found = completion(sql: view.string, cursor: caret.location, schema: editor.schema, forced: forced)
            else { return popup.close() }
            popup.show(found, in: view, theme: editor.theme) { [weak self, weak view] in
                if let self, let view { accept(in: view) }
            }
        }

        private func accept(in view: NSTextView) {
            guard let (item, range) = popup.chosen else { return }
            popup.close()
            view.insertText(item.insert, replacementRange: range)
        }

        @objc func scrolled() { popup.close() }

        func textView(_ textView: NSTextView, shouldChangeTextIn range: NSRange, replacementString: String?) -> Bool {
            typed = replacementString?.count == 1 && range.length == 0
            // While a list is open, deleting narrows or widens it.
            deleted = replacementString?.isEmpty == true && popup.isOpen
            changing = true
            return true
        }

        func textView(_ textView: NSTextView, doCommandBy command: Selector) -> Bool {
            guard popup.isOpen else { return false }
            switch command {
            case #selector(NSResponder.moveUp(_:)): popup.move(-1)
            case #selector(NSResponder.moveDown(_:)): popup.move(1)
            case #selector(NSResponder.insertTab(_:)), #selector(NSResponder.insertNewline(_:)): accept(in: textView)
            case #selector(NSResponder.cancelOperation(_:)), #selector(NSTextView.complete(_:)): popup.close()
            default: return false
            }
            return true
        }

        /// Adds the waiting query at the end, selected, in a way ⌘Z undoes.
        func insert(into view: NSTextView) {
            guard let sql = editor.insertion else { return }
            editor.insertion = nil
            let (addition, selection) = appendedQuery(sql, to: view.string)
            view.insertText(addition, replacementRange: NSRange(location: (view.string as NSString).length, length: 0))
            view.setSelectedRange(selection)
            view.scrollRangeToVisible(selection)
            view.window?.makeFirstResponder(view)
        }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            editor.text = view.string
            colour(view)
            changing = false
            if typed || deleted { offer(in: view, forced: false) } else { popup.close() }
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            if !changing, popup.isOpen, range != popup.caret { popup.close() }
            // This can arrive while SwiftUI is updating the view.
            DispatchQueue.main.async { [editor] in editor.selection = range }
        }
    }
}

/// Reports what closes the completion list, and takes ⌘I.
final class CodeTextView: NSTextView {
    weak var coordinator: SQLEditor.Coordinator?

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        // By character, for keyboards that are not QWERTY.
        if window?.firstResponder === self, event.modifierFlags.contains(.command) {
            if event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
               event.charactersIgnoringModifiers?.lowercased() == "i" {
                coordinator?.offer(in: self, forced: true)
                return true
            }
            // Running, bookmarking or jumping away leaves the list behind.
            coordinator?.popup.close()
        }
        return super.performKeyEquivalent(with: event)
    }

    override func mouseDown(with event: NSEvent) {
        coordinator?.popup.close()
        super.mouseDown(with: event)
    }

    override func resignFirstResponder() -> Bool {
        coordinator?.popup.close()
        return super.resignFirstResponder()
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { coordinator?.popup.close() }
        super.viewWillMove(toWindow: newWindow)
    }
}
