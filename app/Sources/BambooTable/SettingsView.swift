import BambooKit
import SwiftUI

/// What applies to the whole app (⌘,).
struct SettingsView: View {
    @AppStorage(AppModel.idleMinutesKey) private var idleMinutes = AppModel.defaultIdleMinutes

    var body: some View {
        TabView {
            Tab("General", systemImage: "gearshape") { general }
            Tab("Keyboard", systemImage: "keyboard") { ShortcutsPane().padding(20).frame(width: 460) }
        }
    }

    private var general: some View {
        Form {
            Picker("Close idle connections after", selection: $idleMinutes) {
                Text("Never").tag(0)
                ForEach([5, 15, 30, 60], id: \.self) { Text("\($0) minutes").tag($0) }
            }
            Text("Your tabs stay as they are. The next action connects again.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .padding(20)
        .frame(width: 460)
    }
}

/// Says that a tab connected again, and what that lost.
struct ReconnectedStrip: View {
    var losesSession = false
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "moon.zzz").foregroundStyle(.secondary)
            Text("Reconnected after being idle." + (losesSession ? " Session variables and temporary tables were reset." : ""))
            Spacer()
            Button(action: dismiss) { Image(systemName: "xmark") }.buttonStyle(.plain).accessibilityLabel("Dismiss")
        }
        .foregroundStyle(.secondary)
        .padding(8)
        .background(.secondary.opacity(0.1), in: .rect(cornerRadius: 8))
    }
}
