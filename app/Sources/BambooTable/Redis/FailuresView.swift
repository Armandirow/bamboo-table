import BambooKit
import SwiftUI

/// The queues that have failed jobs, beside their reasons.
struct FailedQueueList: View {
    let session: RedisTabSession
    @Binding var chosen: String?

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                row("All queues", session.failures.reduce(0) { $0 + $1.total }, nil)
                ForEach(session.failures) { row($0.queue, $0.total, $0.queue) }
            }
        }
    }

    private func row(_ title: String, _ count: Int, _ queue: String?) -> some View {
        Row(title: title, count: count, selected: chosen == queue) { chosen = queue }
    }

    private struct Row: View {
        let title: String
        let count: Int
        let selected: Bool
        let choose: () -> Void
        @Environment(\.theme) private var theme

        var body: some View {
            Button(action: choose) {
                HStack {
                    Text(title)
                        .fontWeight(selected ? .semibold : .regular)
                        .foregroundStyle(Color(selected ? theme.accent : theme.text))
                        .lineLimit(1)
                    Spacer()
                    if count > 0 { Text("\(count)").font(.caption.bold()).foregroundStyle(.red) }
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color(theme.field, selected ? 1 : 0), in: .rect(cornerRadius: 6))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

/// Why jobs failed, across the queues. Choosing a reason opens its newest job.
struct FailuresView: View {
    let session: RedisTabSession
    let chosen: String?
    @Environment(\.theme) private var theme

    private var shown: [QueueFailures] {
        // A queue that no longer fails leaves nothing to choose.
        guard let chosen, session.failures.contains(where: { $0.queue == chosen }) else { return session.failures }
        return session.failures.filter { $0.queue == chosen }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Failed jobs").font(.title3.bold())
                if session.isLoadingFailures || session.isLoadingQueues { ProgressView().controlSize(.small) }
                Spacer()
                RefreshButton(session: session)
            }
            if session.failures.isEmpty, !session.isLoadingFailures, !session.isLoadingQueues {
                EmptyArt(title: "No failed jobs", message: "No queue holds a failed job.") {}
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 14) { ForEach(shown) { queue($0) } }
                }
            }
        }
        // The queues come first, then what failed in them.
        .task(id: session.isLoadingQueues) {
            if !session.isLoadingQueues { await session.loadFailures() }
        }
    }

    private func queue(_ failures: QueueFailures) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(failures.queue).fontWeight(.semibold)
                Text(failures.read < failures.total
                     ? "\(failures.total) failed, grouped from the newest \(failures.read)" : "\(failures.total) failed")
                    .foregroundStyle(.secondary)
            }
            ForEach(failures.groups) { group in
                Button { Task { await session.open(group) } } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("\(group.count)×").font(.system(.body, design: .monospaced).bold())
                            .frame(minWidth: 44, alignment: .trailing)
                        Text(group.message).foregroundStyle(.red).lineLimit(2).multilineTextAlignment(.leading)
                        Spacer()
                        if let ms = group.lastMs { When(ms: ms).foregroundStyle(.secondary) }
                    }
                    .padding(.vertical, 5)
                    .padding(.horizontal, 8)
                    .background(Color(theme.field), in: .rect(cornerRadius: 6))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Open the newest of these jobs")
            }
        }
    }
}
