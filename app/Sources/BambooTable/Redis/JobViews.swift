import AppKit
import BambooCore
import BambooKit
import SwiftUI

extension JobState {
    var title: String {
        switch self {
        case .waiting: "Waiting"
        case .active: "Active"
        case .delayed: "Delayed"
        case .completed: "Completed"
        case .failed: "Failed"
        case .paused: "Paused"
        case .prioritized: "Prioritized"
        case .waitingChildren: "Waiting on children"
        }
    }

    /// Always offered; the others only when they hold something.
    static let usual: [JobState] = [.waiting, .active, .delayed, .completed, .failed]
    static let all: [JobState] = usual + [.paused, .prioritized, .waitingChildren]
}

/// A time as how long ago, with the exact time on hover.
struct When: View {
    let ms: UInt64

    var body: some View {
        let date = Date(timeIntervalSince1970: Double(ms) / 1000)
        Text(date.formatted(.relative(presentation: .named)))
            .help(date.formatted(date: .abbreviated, time: .standard))
    }
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// A long piece of text. Only its start is drawn, as more would stall the window; copying gives all of it.
struct LongText: View {
    private static let shown = 50_000
    let text: String
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(String(text.prefix(Self.shown)))
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if text.utf8.count > Self.shown, text.count > Self.shown {
                Text("Only the start is shown. Copy gives everything that was read.").foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background(Color(theme.field), in: .rect(cornerRadius: 8))
    }
}

struct QueueDetail: View {
    @Bindable var session: RedisTabSession
    @Environment(\.theme) private var theme

    var body: some View {
        if let queue = session.queue {
            VStack(alignment: .leading, spacing: 6) {
                header(queue)
                jobs(queue)
                if session.jobID != nil {
                    BambooRule()
                    JobDetailView(session: session)
                }
            }
        } else if session.isLoadingQueues {
            ProgressView("Looking for queues…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyArt(title: "No queues", message: "No queue found with the prefix \"\(session.prefix)\".") {
                RefreshButton(session: session)
            }
        }
    }

    private func count(_ queue: String, _ state: JobState) -> Int { session.counts[queue]?[state] ?? 0 }

    private func header(_ queue: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(queue).font(.title3.bold()).lineLimit(1)
                Spacer()
                Toggle("Auto refresh", isOn: $session.autoRefresh).toggleStyle(.switch).controlSize(.mini)
                RefreshButton(session: session)
            }
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(JobState.all.filter {
                        JobState.usual.contains($0) || session.jobState == $0 || count(queue, $0) > 0
                    }, id: \.self) { state in
                        Button("\(state.title) \(count(queue, state))") { Task { await session.select(state: state) } }
                            .buttonStyle(BambooButtonStyle(kind: session.jobState == state ? .primary : .plain))
                    }
                }
            }
            .scrollIndicators(.never)
        }
    }

    private func jobs(_ queue: String) -> some View {
        let total = count(queue, session.jobState)
        let size = RedisTabSession.jobsPerPage
        return VStack(spacing: 4) {
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(session.jobs, id: \.id) { row($0) }
                    if session.jobs.isEmpty {
                        Text("No \(session.jobState.title.lowercased()) jobs").foregroundStyle(.secondary).padding()
                    }
                }
            }
            if session.page > 0 || total > size {
                HStack {
                    Button("Previous") { Task { await session.show(page: session.page - 1) } }
                        .disabled(session.page == 0)
                    Text("Page \(session.page + 1)").foregroundStyle(.secondary)
                    Button("Next") { Task { await session.show(page: session.page + 1) } }
                        .disabled(total <= (session.page + 1) * size)
                    Spacer()
                }
                .buttonStyle(.bambooPlain)
            }
        }
    }

    private func row(_ job: JobSummary) -> some View {
        let selected = session.jobID == job.id
        return Button { Task { await session.select(job: job.id) } } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text("#\(job.id)").font(.system(.body, design: .monospaced)).lineLimit(1)
                    Text(job.missing ? "removed" : job.name).fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    if let runs = job.delayedUntilMs, session.jobState == .delayed {
                        Text("runs"); When(ms: runs)
                    } else if let ms = job.finishedMs ?? job.createdMs {
                        When(ms: ms)
                    }
                    if job.attempts > 0 {
                        Text(job.attempts == 1 ? "1 attempt" : "\(job.attempts) attempts")
                    }
                }
                if let error = job.error, !error.isEmpty, session.jobState == .failed {
                    Text(error).foregroundStyle(.red).lineLimit(1)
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

struct JobDetailView: View {
    let session: RedisTabSession

    var body: some View {
        if let job = session.job {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("#\(job.summary.id) \(job.summary.name)").fontWeight(.semibold).lineLimit(1)
                    Spacer()
                    Button("Copy as JSON") { copyToClipboard(copyJSON(job)) }.buttonStyle(.bambooPlain)
                }
                ScrollView { JobSections(job: job) }
            }
        } else if session.jobGone {
            Text("This job is no longer there; finished jobs can be removed by the queue.")
                .foregroundStyle(.secondary).padding()
        } else {
            ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding()
        }
    }
}

/// Everything a job holds.
struct JobSections: View {
    let job: JobDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            timings(job)
            section("Error", job.failure.text)
            section("Data", job.data.text)
            section("Stack trace", stack(job.stacktrace.text))
            section("Return value", job.returnValue.text)
            section("Progress", job.progress.text)
            section("Options", job.options.text)
        }
    }

    private func timings(_ job: JobDetail) -> some View {
        HStack(spacing: 12) {
            if let ms = job.summary.createdMs { Text("Created"); When(ms: ms) }
            if let ms = job.processedMs { Text("Started"); When(ms: ms) }
            if let ms = job.summary.finishedMs { Text("Finished"); When(ms: ms) }
            if let start = job.processedMs, let end = job.summary.finishedMs, end >= start {
                Text("Took \(Duration.milliseconds(Int(end - start)).formatted(.units(width: .narrow)))")
            }
            if let ms = job.summary.delayedUntilMs { Text("Runs"); When(ms: ms) }
            if job.summary.attempts > 0 { Text("Attempts \(job.summary.attempts)") }
        }
        .foregroundStyle(.secondary)
    }

    /// Bull keeps the traces as a list of strings.
    private func stack(_ text: String) -> String {
        let traces = try? JSONDecoder().decode([String].self, from: Data(text.utf8))
        return traces?.joined(separator: "\n\n") ?? text
    }

    @ViewBuilder private func section(_ title: String, _ text: String) -> some View {
        if !text.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.caption.bold()).foregroundStyle(.secondary)
                LongText(text: indentedJSON(text) ?? text)
            }
        }
    }
}
