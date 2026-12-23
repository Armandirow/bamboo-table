import BambooKit
import SwiftUI

struct BambooButtonStyle: ButtonStyle {
    enum Kind { case primary, plain, danger }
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
                .foregroundStyle(Color(kind == .primary ? theme.onAccent
                    : kind == .danger ? RGB(hex: "#E5534B")!.legible(on: theme.field) : theme.text))
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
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
    @Environment(\.theme) private var theme
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .labelsHidden()
            .focused($focused)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color(theme.input), in: .rect(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color(focused ? theme.accent : theme.inputBorder), lineWidth: focused ? 2 : 1)
            }
    }
}

extension View {
    func bambooInput() -> some View { modifier(BambooInput()) }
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
