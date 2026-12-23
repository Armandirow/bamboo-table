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
        let items = jumpItems(model.workspace, query: query)

        VStack(spacing: 0) {
            TextField("Jump to a group or tab…", text: $query)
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
                    VStack(spacing: 2) {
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
                            .id(index)
                        }
                        if items.isEmpty {
                            Text("No match").foregroundStyle(.secondary).padding()
                        }
                    }
                    .padding(6)
                }
                .onChange(of: selection) { scroll.scrollTo(selection) }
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
        model.mutate { $0.jump(to: items[selection].target) }
        _ = close()
    }

    private func close() -> KeyPress.Result {
        ui.showsQuickJump = false
        return .handled
    }
}
