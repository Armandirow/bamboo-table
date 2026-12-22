import BambooKit
import SwiftUI

struct ContentPane: View {
    @Bindable var session: TabSession

    var body: some View {
        if let content = session.content {
            Text("\(content.rows.count) rows loaded").foregroundStyle(.secondary)
        } else {
            ContentUnavailableView("Select a table", systemImage: "tablecells")
        }
    }
}
