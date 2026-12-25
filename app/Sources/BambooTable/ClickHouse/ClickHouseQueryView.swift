import BambooCore
import BambooKit
import Charts
import SwiftUI

struct ClickHouseQueryView: View {
    @Bindable var session: ClickHouseTabSession
    let tabID: UUID
    @Environment(AppModel.self) private var model
    @Environment(\.theme) private var theme
    @State private var selection = NSRange(location: 0, length: 0)
    /// The statement being bookmarked, while its name is asked for.
    @State private var bookmarking: String?
    @State private var name = ""
    @State private var copyNote: String?
    @State private var row: [Cell]?
    @Environment(\.rowContext) private var context

    private var text: Binding<String> {
        Binding { model.workspace.tabs.first { $0.id == tabID }?.text ?? "" }
            set: { model.setText($0, tab: tabID) }
    }

    var body: some View {
        VSplitView {
            VStack(spacing: 6) {
                SQLEditor(text: text, selection: $selection, insertion: $session.insertion, schema: session.schema)
                    .clipShape(.rect(cornerRadius: 8))
                HStack {
                    Button("Run  \(Shortcuts.shared.label(.run))") { Task { await session.run(sql: text.wrappedValue, selection: selection) } }
                        .shortcut(.run)
                        .buttonStyle(.bamboo)
                        .disabled(session.isRunning)
                    Button("☆ Bookmark  \(Shortcuts.shared.label(.bookmark))") {
                        name = ""
                        bookmarking = session.statement(in: text.wrappedValue, selection: selection)
                    }
                    .shortcut(.bookmark)
                    .buttonStyle(.bambooPlain)
                    Spacer()
                    summary
                }
            }
            .frame(minHeight: 110, idealHeight: 170)
            results.frame(minHeight: 120, maxHeight: .infinity)
                .overlay {
                    if let query = session.running { RunningPanel(query: query) { session.cancel() } }
                }
        }
        .alert("Name this bookmark", isPresented: Binding(get: { bookmarking != nil }, set: { _ in }),
               presenting: bookmarking) { statement in
            TextField("Name", text: $name)
            Button("Save") { keep(statement) }
            Button("Cancel", role: .cancel) { bookmarking = nil }
        }
        .confirmsRun(session.confirmation, in: session.config.database,
                     confirm: { typed in Task { await session.confirm(typed: typed) } }, decline: session.decline)
    }

    private func keep(_ statement: String) {
        bookmarking = nil
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let connection = model.workspace.tabs.first(where: { $0.id == tabID })?.connectionID
        else { return }
        model.editLibrary { $0.bookmark(statement, name: trimmed, connection: connection) }
    }

    @ViewBuilder private var results: some View {
        if let error = session.queryError {
            VStack {
                ErrorStrip(text: error) { session.queryError = nil }
                Spacer()
            }
        } else if let result = session.queryResult {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    BambooSegmented(label: "Show as", selection: $session.showsChart,
                                    segments: [("Table", false), ("Chart", true)])
                    if let copyNote { Text(copyNote).foregroundStyle(.secondary).lineLimit(1) }
                    Spacer()
                }
                if session.showsChart {
                    ResultChart(result: result)
                } else {
                    DataGrid(result: result.grid, theme: theme, notify: { copyNote = $0 }, onRow: { cells, _ in row = cells },
                             names: result.columns.map { context.hints.names(column: $0.name, table: nil) })
                        .tellsRow { owner in
                            ShownRow(owner: owner, fields: row.map { rowFields(columns: result.columns, cells: $0, hints: context.hints) } ?? [],
                                     part: Binding { session.rowPart } set: { session.rowPart = $0 })
                        }
                }
            }
        } else if session.wasStopped {
            ContentUnavailableView("Query stopped", systemImage: "stop.circle")
        } else {
            ContentUnavailableView("\(Shortcuts.shared.label(.run)) runs the statement at the cursor", systemImage: "terminal")
        }
    }

    @ViewBuilder private var summary: some View {
        if let result = session.queryResult {
            let read = ByteCountFormatter.string(fromByteCount: Int64(clamping: result.bytesRead), countStyle: .binary)
            // An answer cut short carries no statistics.
            Text(result.rowsRead == 0 ? "\(result.rows.count) rows"
                 : "\(result.rows.count) rows · \(result.elapsedMs) ms · read \(result.rowsRead.formatted()) rows, \(read)")
                .foregroundStyle(.secondary)
                .lineLimit(1)
            if result.capped {
                Label("First \(result.rows.count.formatted()) rows only", systemImage: "scissors").foregroundStyle(.orange)
            }
        }
    }
}

struct ResultChart: View {
    let result: ChAnswer
    @Environment(\.theme) private var theme
    @State private var value: String?

    var body: some View {
        if let data = chartData(columns: result.columns, rows: result.rows, value: value) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if data.values.count > 1 {
                        Picker("Value", selection: Binding(get: { data.value }, set: { value = $0 })) {
                            ForEach(data.values, id: \.self) { Text($0).tag($0) }
                        }
                        .fixedSize()
                    } else {
                        Text(data.value).fontWeight(.semibold)
                    }
                    Text("by \(data.label)").foregroundStyle(.secondary)
                    if data.points.count == ChartData.limit {
                        Text("first \(ChartData.limit) points").foregroundStyle(.orange)
                    }
                }
                Chart(Array(data.points.enumerated()), id: \.offset) { _, point in
                    if data.overTime {
                        LineMark(x: .value(data.label, point.x), y: .value(data.value, point.y))
                            .foregroundStyle(Color(theme.accent))
                    } else {
                        BarMark(x: .value(data.label, point.x), y: .value(data.value, point.y))
                            .foregroundStyle(Color(theme.accent))
                    }
                }
                // Every label would be cut to nothing, so about five are written.
                .chartXAxis {
                    let step = max(1, (data.points.count + 4) / 5)
                    let written = Set(stride(from: 0, to: data.points.count, by: step).map { data.points[$0].x })
                    AxisMarks { mark in
                        if let label = mark.as(String.self), written.contains(label) {
                            AxisTick()
                            AxisValueLabel(collisionResolution: .disabled) { Text(label).fixedSize() }
                        }
                    }
                }
                // The outer labels reach past the plot.
                .padding(.horizontal, 24)
            }
            .padding(6)
        } else {
            ContentUnavailableView("Nothing to chart", systemImage: "chart.bar",
                                   description: Text("A chart needs a column of numbers."))
        }
    }
}
