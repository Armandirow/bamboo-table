import AppKit
import BambooKit
import SwiftUI

struct MariaTabView: View {
    @Bindable var session: TabSession
    let tabID: UUID
    @State private var arrows: Any?

    var body: some View {
        switch session.state {
        case .connecting:
            ProgressView("Connecting…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let reason):
            EmptyArt(title: "Not connected", message: reason, faded: true) {
                Button("Reconnect") { Task { await session.reconnect() } }
                    .buttonStyle(.bamboo)
            }
        case .ready:
            HStack(spacing: 0) {
                TableList(session: session, tabID: tabID).frame(width: 200)
                BambooRule(vertical: true)
                detail
            }
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                if session.canGoBack || session.canGoForward {
                    Button { Task { await session.goBack() } } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.bambooIcon)
                        .keyboardShortcut("[")
                        .disabled(!session.canGoBack)
                        .help("Back (⌘←)")
                        .accessibilityLabel("Back")
                    Button { Task { await session.goForward() } } label: { Image(systemName: "chevron.right") }
                        .buttonStyle(.bambooIcon)
                        .keyboardShortcut("]")
                        .disabled(!session.canGoForward)
                        .help("Forward (⌘→)")
                        .accessibilityLabel("Forward")
                }
                BambooSegmented(label: "View", selection: $session.mode,
                                segments: [("Structure", .structure), ("Content", .content)])
                if session.mode != .query, let table = session.table {
                    Text(table).fontWeight(.semibold).lineLimit(1)
                }
                Spacer()
                QueryTab(selection: $session.mode, value: .query)
            }
            if session.closedForInactivity {
                ReconnectedStrip(losesSession: true) { session.closedForInactivity = false }
            }
            if let error = session.errorMessage {
                ErrorStrip(text: error) { session.errorMessage = nil }
            }
            Group {
                switch session.mode {
                case .structure: StructureView(session: session)
                case .content: ContentPane(session: session)
                case .query: QueryView(session: session, tabID: tabID)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
        .opensClaude(when: session.mode == .query)
        .onAppear(perform: watchArrows)
        .onDisappear {
            if let arrows { NSEvent.removeMonitor(arrows) }
            arrows = nil
        }
    }

    /// Not a keyboard shortcut, which would take ⌘← and ⌘→ from text being typed.
    private func watchArrows() {
        guard arrows == nil else { return }
        arrows = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [session] event in
            guard event.window?.identifier?.rawValue.hasPrefix("main") == true,
                  let step = navigationStep(event, typingIn: event.window?.firstResponder),
                  step == .back ? session.canGoBack : session.canGoForward else { return event }
            Task { if step == .back { await session.goBack() } else { await session.goForward() } }
            return nil
        }
    }
}

enum NavigationStep { case back, forward }

/// What ⌘← and ⌘→ ask for. Nil while text is being typed, where they move the cursor.
@MainActor func navigationStep(_ event: NSEvent, typingIn responder: NSResponder?) -> NavigationStep? {
    guard event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
          !(responder is NSText) else { return nil }
    return switch event.keyCode {
    case 123: .back
    case 124: .forward
    default: nil
    }
}

struct ErrorStrip: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            Text(text).textSelection(.enabled)
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain)
        }
        .padding(8)
        .background(.orange.opacity(0.15), in: .rect(cornerRadius: 8))
    }
}
