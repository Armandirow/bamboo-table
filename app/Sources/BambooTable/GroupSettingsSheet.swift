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
            Form {
                TextField("Name", text: $group.name)
                LabeledContent("Colour") {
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
                Toggle("Warning banner", isOn: $group.showsBanner)
                Toggle("Confirm before write", isOn: $group.confirmsWrites)
            }
            .formStyle(.grouped)
            HStack {
                Button("Delete group…", role: .destructive) { confirmingDelete = true }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.mutate { $0.updateGroup(group) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(group.name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .padding()
        }
        .frame(width: 440)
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
