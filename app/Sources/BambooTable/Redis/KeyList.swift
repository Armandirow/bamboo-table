import BambooKit
import SwiftUI

struct KeyList: View {
    @Bindable var session: RedisTabSession
    @State private var tree: [KeyNode] = []
    @State private var open: Set<String> = []
    @Environment(\.theme) private var theme

    /// Few enough results of a filter are shown unfolded.
    private var unfolded: Bool { !session.keyFilter.isEmpty && session.keys.count <= 200 }

    var body: some View {
        VStack(spacing: 6) {
            TextField("Filter keys, then ↩", text: $session.keyFilter)
                .bambooField()
                .onSubmit { Task { await session.scanKeys() } }
            ScrollView {
                LazyVStack(spacing: 1) {
                    ForEach(rows(tree, depth: 0), id: \.node.id) { row($0.node, depth: $0.depth) }
                    if session.isScanning {
                        ProgressView().controlSize(.small).padding(6)
                    } else if session.keys.isEmpty {
                        Text("No keys").foregroundStyle(.secondary).padding()
                    }
                    if session.keysPaused {
                        Button("Show more keys") { Task { await session.continueScan() } }
                            .buttonStyle(.bambooPlain)
                            .padding(6)
                    }
                }
            }
        }
        .onChange(of: session.keys, initial: true) { tree = keyTree(session.keys) }
        .onAppear {
            if !session.hasScannedKeys { Task { await session.scanKeys() } }
        }
    }

    private func isOpen(_ node: KeyNode) -> Bool { unfolded || open.contains(node.id) }

    private func rows(_ nodes: [KeyNode], depth: Int) -> [(node: KeyNode, depth: Int)] {
        nodes.flatMap { node in
            [(node: node, depth: depth)] + (isOpen(node) ? rows(node.children ?? [], depth: depth + 1) : [])
        }
    }

    private func row(_ node: KeyNode, depth: Int) -> some View {
        let selected = node.key != nil && node.key == session.selectedKey
        return Button {
            if let key = node.key {
                Task { await session.select(key: key) }
            } else if open.remove(node.id) == nil {
                open.insert(node.id)
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: isOpen(node) ? "chevron.down" : "chevron.right")
                    .font(.caption2)
                    .frame(width: 10)
                    .opacity(node.children == nil ? 0 : 1)
                Text(node.label)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(Color(selected ? theme.accent : theme.text))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if node.children != nil { Text("\(node.count)").font(.caption).foregroundStyle(.secondary) }
            }
            .padding(.leading, CGFloat(depth) * 12 + 4)
            .padding(.trailing, 8)
            .padding(.vertical, 3)
            .background(Color(theme.field, selected ? 1 : 0), in: .rect(cornerRadius: 6))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(node.key.map { String(decoding: $0, as: UTF8.self) } ?? node.label)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
