import BambooKit
import SwiftUI

/// Over the results while a query takes its time: what runs, for how long, and a way to stop it.
struct RunningPanel: View {
    let query: RunningQuery
    let kill: () -> Void
    @Environment(\.theme) private var theme

    var body: some View {
        TimelineView(.periodic(from: query.since, by: 1)) { time in
            let seconds = Int(max(0, time.date.timeIntervalSince(query.since)) + 0.05)
            // Quick ones come and go without it.
            if seconds >= 1 { panel(seconds) }
        }
    }

    private func panel(_ seconds: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProgressView().controlSize(.small)
                Text("Query running").fontWeight(.semibold)
                Spacer()
                Text(String(format: "%d:%02d", seconds / 60, seconds % 60)).monospacedDigit().foregroundStyle(.secondary)
            }
            Text(query.sql.prefix(600))
                .font(.system(size: 11, design: .monospaced))
                .lineLimit(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(Color(theme.field), in: .rect(cornerRadius: 8))
            if let problem = query.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).lineLimit(3)
            }
            HStack {
                Spacer()
                if query.isStopping {
                    Text("Stopping…").foregroundStyle(.secondary)
                } else {
                    Button("Kill  \(Shortcuts.shared.label(.stop))", action: kill).buttonStyle(.bambooDanger).shortcut(.stop)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: 420)
        .background(Color(theme.background), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(.secondary.opacity(0.3)) }
        .shadow(radius: 12, y: 4)
        .padding()
    }
}
