import BambooKit
import SwiftUI

struct RedisTabView: View {
    @Bindable var session: RedisTabSession
    @Environment(\.theme) private var theme
    @State private var failedQueue: String?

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
                column.frame(width: 200)
                BambooRule(vertical: true)
                detail
            }
            .task(id: session.autoRefresh) {
                while session.autoRefresh, !Task.isCancelled {
                    // Cancelled when the switch or the tab goes, which ends the loop.
                    try? await Task.sleep(for: .seconds(5))
                    guard !Task.isCancelled else { return }
                    await session.refreshCounts()
                }
            }
        }
    }

    private var column: some View {
        VStack(spacing: 6) {
            Text("db \(session.config.database)")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            BambooSegmented(label: "List", selection: $session.side,
                            segments: [("Queues", .queues), ("Failed", .failed), ("Keys", .keys)], fills: true)
            switch session.side {
            case .queues: QueueList(session: session)
            case .failed: FailedQueueList(session: session, chosen: $failedQueue)
            case .keys: KeyList(session: session)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 6) {
            if session.closedForInactivity {
                ReconnectedStrip { session.closedForInactivity = false }
            }
            if let error = session.errorMessage {
                ErrorStrip(text: error) { session.errorMessage = nil }
            }
            Group {
                switch session.side {
                case .queues: QueueDetail(session: session)
                case .failed: FailuresView(session: session, chosen: failedQueue)
                case .keys: KeyDetailView(session: session)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(8)
    }
}

struct RefreshButton: View {
    let session: RedisTabSession

    var body: some View {
        Button { Task { await session.refresh() } } label: { Image(systemName: "arrow.clockwise") }
            .buttonStyle(.bambooIcon)
            .shortcut(.refresh)
            .help("Refresh (\(Shortcuts.shared.label(.refresh)))")
            .accessibilityLabel("Refresh")
    }
}
