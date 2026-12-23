import AppKit
import BambooKit
import SwiftUI

/// A plain text view for code: nothing gets "corrected", quotes stay straight.
struct SQLEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selection: NSRange
    @Binding var insertion: String?

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.delegate = context.coordinator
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
        view.string = text
        paint(view, context.environment.theme)
        view.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.editor = self
        guard let view = scroll.documentView as? NSTextView else { return }
        if view.string != text { view.string = text }
        paint(view, context.environment.theme)
        // Later, as typing into the view changes state that SwiftUI is reading now.
        if insertion != nil {
            DispatchQueue.main.async { [coordinator = context.coordinator, weak view] in
                if let view { coordinator.insert(into: view) }
            }
        }
    }

    private func paint(_ view: NSTextView, _ theme: Theme) {
        view.backgroundColor = NSColor(theme.field)
        view.textColor = NSColor(theme.text)
        view.insertionPointColor = NSColor(theme.accent)
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var editor: SQLEditor

        init(_ editor: SQLEditor) { self.editor = editor }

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
        }

        func textViewDidChangeSelection(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            let range = view.selectedRange()
            // This can arrive while SwiftUI is updating the view.
            DispatchQueue.main.async { [editor] in editor.selection = range }
        }
    }
}
