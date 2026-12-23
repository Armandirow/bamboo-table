import BambooKit
import SwiftUI

struct QuickJumpView: View {
    @Environment(AppModel.self) private var model
    @Environment(UIState.self) private var ui
    @Environment(\.theme) private var theme
    @State private var query = ""
    @State private var selection = 0
    @FocusState private var focused: Bool

    var body: some View {
        let session = current
        let elastic = currentElastic
        let clickHouse = currentClickHouse
        let other = elastic?.shownIndices.map(\.name) ?? clickHouse.map { $0.tables.map($0.label) } ?? []
        let items = jumpItems(model.workspace, query: query, tables: session?.tables.map(\.name) ?? other,
                              database: session?.database ?? (elastic != nil ? "index" : clickHouse != nil ? "table" : ""))

        VStack(spacing: 0) {
            TextField("Jump to a group, tab or table…", text: $query)
                .textFieldStyle(.plain)
                .font(.title3)
                .padding(12)
                .focused($focused)
                .onSubmit { choose(items) }
                .onKeyPress(.downArrow) { move(1, items.count) }
                .onKeyPress(.upArrow) { move(-1, items.count) }
                .onKeyPress(.escape) { close() }
            BambooRule()
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
                            HStack {
                                Text(item.title)
                                Spacer()
                                Text(item.subtitle).foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color(theme.accent, index == selection ? 0.18 : 0), in: .rect(cornerRadius: 6))
                            .contentShape(.rect)
                            .onTapGesture { selection = index; choose(items) }
                        }
                        if items.isEmpty {
                            Text("No match").foregroundStyle(.secondary).padding()
                        }
                    }
                    .padding(6)
                }
                .onChange(of: selection) {
                    if items.indices.contains(selection) { scroll.scrollTo(items[selection].id) }
                }
            }
            .frame(height: 260)
        }
        .frame(width: 440)
        .background(Color(theme.background), in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(Color(theme.line)) }
        .shadow(radius: 20)
        .onAppear { focused = true }
        .onChange(of: query) { selection = 0 }
    }

    private func move(_ step: Int, _ count: Int) -> KeyPress.Result {
        if count > 0 { selection = (selection + step + count) % count }
        return .handled
    }

    private func choose(_ items: [JumpItem]) {
        guard items.indices.contains(selection) else { return }
        let target = items[selection].target
        if case .table(let name) = target, let session = current {
            session.mode = .content
            Task { await session.select(table: name) }
        } else if case .table(let name) = target, let elastic = currentElastic {
            elastic.view = .documents
            Task { await elastic.select(index: name) }
        } else if case .table(let name) = target, let clickHouse = currentClickHouse {
            Task { await clickHouse.select(table: name) }
        } else {
            model.mutate { $0.jump(to: target) }
        }
        _ = close()
    }

    /// The active tab's connection, when it is there to ask.
    private var current: TabSession? {
        guard let tab = model.workspace.activeTabID, let session = model.session(for: tab),
              session.state == .ready else { return nil }
        return session
    }

    private var currentElastic: ElasticTabSession? {
        guard let tab = model.workspace.activeTabID, let session = model.elasticSession(for: tab),
              session.state == .ready else { return nil }
        return session
    }

    private var currentClickHouse: ClickHouseTabSession? {
        guard let tab = model.workspace.activeTabID, let session = model.clickHouseSession(for: tab),
              session.state == .ready else { return nil }
        return session
    }

    private func close() -> KeyPress.Result {
        ui.showsQuickJump = false
        return .handled
    }
}
