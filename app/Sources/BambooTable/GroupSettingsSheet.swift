import AppKit
import BambooKit
import SwiftUI

struct GroupSettingsSheet: View {
    @State var group: ConnectionGroup
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDelete = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 12) {
                Text("Group settings").font(.title3.bold()).frame(maxWidth: .infinity, alignment: .leading)
                FormRow("Name") { TextField("Name", text: $group.name).bambooInput() }
                FormRow("Colour") {
                    HStack(spacing: 8) {
                        ForEach(Palette.groupColors, id: \.self) { hex in
                            Button {
                                group.colorHex = hex
                            } label: {
                                Circle()
                                    .fill(Color(RGB(hex: hex) ?? .white))
                                    .frame(width: 20, height: 20)
                                    .overlay { Circle().strokeBorder(.primary, lineWidth: group.colorHex == hex ? 2 : 0) }
                            }
                            .buttonStyle(.plain)
                        }
                        ColorPicker("Custom colour", selection: customColor, supportsOpacity: false)
                            .labelsHidden()
                    }
                }
                FormRow("Banner") { Toggle("Warning banner", isOn: $group.showsBanner).toggleStyle(.switch) }
                confirmations("You", $group.levels, changes: Confirmations.allCases)
                confirmations("Claude", $group.agent, changes: [.once, .twice])
                Text("Removing data always asks you twice. Claude can never do it.")
                    .font(.callout).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding([.horizontal, .top])
            HStack {
                Button("Delete group…", role: .destructive) { confirmingDelete = true }
                    .buttonStyle(.bambooDanger)
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .buttonStyle(.bambooPlain)
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.mutate { $0.updateGroup(group) }
                    dismiss()
                }
                .buttonStyle(.bamboo)
                .keyboardShortcut(.defaultAction)
                .disabled(group.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()
        }
        .frame(width: 440)
        .themedSheet(group)
        .confirmationDialog("Delete “\(group.name)”?", isPresented: $confirmingDelete) {
            Button("Delete group", role: .destructive) {
                model.deleteGroup(group.id)
                dismiss()
            }
        } message: {
            Text(deleteWarning(openTabs: model.openTabCount(group: group.id), pending: model.pendingChanges(group: group.id),
                               "Its connections and saved passwords are removed."))
        }
    }

    @ViewBuilder private func confirmations(_ who: String, _ levels: Binding<ConfirmationLevels>,
                                            changes: [Confirmations]) -> some View {
        Text("Ask before running: \(who)").fontWeight(.semibold).frame(maxWidth: .infinity, alignment: .leading)
        FormRow("Reads") {
            BambooSegmented(label: "\(who), reads", selection: levels.reads, segments: segments(Confirmations.allCases))
        }
        FormRow("Changes") {
            BambooSegmented(label: "\(who), changes", selection: levels.changes, segments: segments(changes))
        }
    }

    private func segments(_ choices: [Confirmations]) -> [(title: String, value: Confirmations)] {
        choices.map { choice in
            switch choice {
            case .none: ("Never", choice)
            case .once: ("Once", choice)
            case .twice: ("Twice", choice)
            }
        }
    }

    private var customColor: Binding<Color> {
        Binding {
            Color(.of(group))
        } set: { color in
            guard let c = NSColor(color).usingColorSpace(.sRGB) else { return }
            let byte = { (v: CGFloat) in Int((min(max(v, 0), 1) * 255).rounded()) }
            group.colorHex = String(format: "#%02X%02X%02X", byte(c.redComponent), byte(c.greenComponent), byte(c.blueComponent))
        }
    }
}

func deleteWarning(openTabs: Int, pending: Int, _ rest: String) -> String {
    let tabs = openTabs == 1 ? "1 open tab will be closed." : "\(openTabs) open tabs will be closed."
    let lost = pending > 0 ? "Edits not written to the database will be lost. " : ""
    return "\(tabs) \(lost)\(rest) This cannot be undone."
}
