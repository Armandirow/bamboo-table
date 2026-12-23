import AppKit
import BambooKit
import SwiftUI

struct RequestView: View {
    let session: ElasticTabSession
    let tabID: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme

    private static let example = "GET _cat/indices?v"

    private var text: String {
        let saved = model.workspace.tabs.first { $0.id == tabID }?.text ?? ""
        return saved.isEmpty ? Self.example : saved
    }

    var body: some View {
        VSplitView {
            VStack(alignment: .leading, spacing: 6) {
                PlainEditor(text: Binding(get: { text }, set: { model.setText($0, tab: tabID) }),
                            color: NSColor(theme.text))
                    .background(Color(theme.field), in: .rect(cornerRadius: 8))
                HStack {
                    Button("Run ⌘↩") { Task { await session.send(text) } }
                        .buttonStyle(.bamboo)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(session.isSending)
                    Text("Only requests that read are sent.").foregroundStyle(.secondary)
                    Spacer()
                    if let response = session.response {
                        Text("\(response.status) · \(response.tookMs) ms").foregroundStyle(.secondary)
                        Button("Copy") { copyToClipboard(response.body) }.buttonStyle(.bambooPlain)
                    }
                }
            }
            .frame(minHeight: 120)
            Group {
                if session.isSending {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if let response = session.response {
                    VStack(alignment: .leading, spacing: 4) {
                        if response.cut { Text("Only the first 5 MB are shown.").foregroundStyle(.orange) }
                        // A text view stays quick with a long answer.
                        PlainEditor(text: .constant(response.body), color: NSColor(theme.text), editable: false)
                    }
                } else {
                    Color.clear
                }
            }
            .frame(minHeight: 120)
        }
    }
}

/// A code text view that leaves quotes and dashes as typed, which JSON needs.
struct PlainEditor: NSViewRepresentable {
    @Binding var text: String
    let color: NSColor
    var editable = true

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: PlainEditor
        init(_ parent: PlainEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            parent.text = view.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        let view = scroll.documentView as! NSTextView
        view.delegate = context.coordinator
        view.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        view.isEditable = editable
        view.isRichText = false
        view.allowsUndo = editable
        view.drawsBackground = false
        scroll.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.textContainerInset = NSSize(width: 4, height: 6)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        let view = scroll.documentView as! NSTextView
        if view.string != text { view.string = text }
        view.textColor = color
        view.insertionPointColor = color
    }
}
