import BambooKit
import SwiftUI

struct BambooButtonStyle: ButtonStyle {
    /// `icon` is a plain button with a symbol alone, kept narrow.
    enum Kind { case primary, plain, danger, icon }
    let kind: Kind

    func makeBody(configuration: Configuration) -> some View {
        Face(kind: kind, configuration: configuration)
    }

    private struct Face: View {
        let kind: Kind
        let configuration: Configuration
        @Environment(\.theme) private var theme
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            configuration.label
                .fontWeight(kind == .primary ? .bold : .regular)
                // A narrow window takes room from texts that can lose it, not from buttons.
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(Color(kind == .primary ? theme.onAccent
                    : kind == .danger ? RGB(hex: "#E5534B")!.legible(on: theme.field) : theme.text))
                .padding(.horizontal, kind == .icon ? 6 : 12)
                .padding(.vertical, 5)
                .frame(minHeight: 26)
                .background(Color(kind == .primary ? theme.accent : theme.field), in: .rect(cornerRadius: 8))
                .overlay {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color(kind == .primary ? theme.accent : theme.line))
                }
                .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
                .contentShape(.rect(cornerRadius: 8))
        }
    }
}

extension ButtonStyle where Self == BambooButtonStyle {
    static var bamboo: BambooButtonStyle { BambooButtonStyle(kind: .primary) }
    static var bambooPlain: BambooButtonStyle { BambooButtonStyle(kind: .plain) }
    static var bambooIcon: BambooButtonStyle { BambooButtonStyle(kind: .icon) }
    static var bambooDanger: BambooButtonStyle { BambooButtonStyle(kind: .danger) }
}

/// A one-point separator in the theme's line colour.
struct BambooRule: View {
    var vertical = false
    @Environment(\.theme) private var theme

    var body: some View {
        Color(theme.line).frame(width: vertical ? 1 : nil, height: vertical ? nil : 1)
    }
}

/// An empty screen: the young shoot, what is going on, and what to do about it.
struct EmptyArt<Actions: View>: View {
    let title: String
    let message: String
    var faded = false
    @ViewBuilder var actions: Actions
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            Image(nsImage: Artwork.shoot(fill: theme.accent, cut: theme.background))
                .resizable()
                .frame(width: faded ? 115 : 172, height: faded ? 120 : 180)
                .opacity(faded ? 0.35 : 1)
                .accessibilityHidden(true)
            Text(title).font(.title2.bold())
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
            actions.padding(.top, 4)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The fill and border that make a text field stand out in a sheet.
private struct BambooInput: ViewModifier {
    /// In a sheet a field needs its own fill and border; in the window the field colour is enough.
    let inSheet: Bool
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .labelsHidden()
            .focused($focused)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(inSheet ? theme.input : theme.field), in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(focused ? Color(theme.accent) : inSheet ? Color(theme.inputBorder) : .clear,
                                  lineWidth: focused ? 2 : 1)
            }
    }
}

extension View {
    func bambooInput() -> some View { modifier(BambooInput(inSheet: true)) }
    func bambooField() -> some View { modifier(BambooInput(inSheet: false)) }
}

/// A labelled line of a sheet.
struct FormRow<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    init(_ label: String, @ViewBuilder content: () -> Content) {
        self.label = label
        self.content = content()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(label).foregroundStyle(.secondary).frame(width: 96, alignment: .trailing)
            content.frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// A choice between a few things, the current one filled with the accent.
struct BambooSegmented<Value: Hashable>: View {
    let label: String
    @Binding var selection: Value
    let segments: [(title: String, value: Value)]
    /// Shares the whole width instead of fitting the titles.
    var fills = false
    @Environment(\.theme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(segments, id: \.value) { segment($0.title, $0.value) }
        }
        .padding(3)
        .background(Color(theme.field), in: .rect(cornerRadius: 9))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
    }

    private func segment(_ title: String, _ value: Value) -> some View {
        let selected = selection == value
        return Button { selection = value } label: {
            Text(title)
                .fontWeight(selected ? .bold : .regular)
                .foregroundStyle(Color(selected ? theme.onAccent : theme.text))
                .lineLimit(1)
                .padding(.horizontal, fills ? 4 : 14)
                .padding(.vertical, 3)
                .frame(maxWidth: fills ? .infinity : nil)
                .background(Color(theme.accent, selected ? 1 : 0), in: .rect(cornerRadius: 7))
                .contentShape(.rect(cornerRadius: 7))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// A popup list drawn as a field; the system's own popup button does not take the theme.
struct BambooPicker<Value: Hashable, Options: View>: View {
    let title: String
    let current: String
    @Binding var selection: Value
    @ViewBuilder var options: Options
    var fill: KeyPath<Theme, RGB> = \.field
    @Environment(\.theme) private var theme

    var body: some View {
        Menu {
            Picker(title, selection: $selection) { options }
                .pickerStyle(.inline)
                .labelsHidden()
        } label: {
            HStack {
                Text(current).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.up.chevron.down").font(.caption).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(Color(theme[keyPath: fill]), in: .rect(cornerRadius: 8))
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(Color(theme.line)) }
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel(title)
    }
}
