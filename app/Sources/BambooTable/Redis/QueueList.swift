import BambooKit
import SwiftUI

struct QueueList: View {
    let session: RedisTabSession
    @Environment(\.theme) private var theme

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 1) {
                ForEach(session.queues, id: \.self) { row($0) }
                if session.isLoadingQueues { ProgressView().controlSize(.small).padding(6) }
            }
        }
    }

    private func row(_ name: String) -> some View {
        let selected = session.queue == name
        let failed = session.counts[name]?[.failed] ?? 0
        return Button { Task { await session.select(queue: name) } } label: {
            HStack {
                Text(name)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(Color(selected ? theme.accent : theme.text))
                    .lineLimit(1)
                Spacer()
                if failed > 0 {
                    Text("\(failed)").font(.caption.bold()).foregroundStyle(.red)
                        .accessibilityLabel("\(failed) failed")
                }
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
