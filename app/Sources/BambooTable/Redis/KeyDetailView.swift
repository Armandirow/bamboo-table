import BambooCore
import BambooKit
import SwiftUI

struct KeyDetailView: View {
    let session: RedisTabSession
    @Environment(\.theme) private var theme

    var body: some View {
        if let key = session.selectedKey {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(String(decoding: key, as: UTF8.self))
                        .font(.title3.bold()).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Spacer()
                    if let detail = session.keyDetail {
                        Button("Copy") { copyToClipboard(copyText(detail)) }.buttonStyle(.bambooPlain)
                    }
                    RefreshButton(session: session)
                }
                if let detail = session.keyDetail {
                    facts(detail)
                    ScrollView { value(detail.value) }
                } else if session.keyGone {
                    Text("This key is no longer there.").foregroundStyle(.secondary)
                } else if session.errorMessage == nil {
                    ProgressView().controlSize(.small)
                }
                Spacer(minLength: 0)
            }
        } else {
            EmptyArt(title: "Keys", message: "Choose a key to see its value.") { RefreshButton(session: session) }
        }
    }

    private func facts(_ detail: KeyDetail) -> some View {
        let size = if case .text = detail.value { "\(detail.size) bytes" } else { "\(detail.size) items" }
        let expiry = detail.ttlMs.map {
            "expires in " + Duration.milliseconds(Int($0))
                .formatted(.units(allowed: [.days, .hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 2))
        }
        return HStack(spacing: 12) {
            Text(detail.typeName)
            Text(expiry ?? "no expiry")
            if detail.value != .unsupported { Text(size) }
            if detail.more { Text("Only part is shown").foregroundStyle(.orange) }
        }
        .foregroundStyle(.secondary)
    }

    @ViewBuilder private func value(_ value: RedisValue) -> some View {
        switch value {
        case .text(let text):
            LongText(text: (indentedJSON(text.text) ?? text.text) + (text.binary ? "  (binary)" : ""))
        case .fields(let fields):
            table(fields.map { (shown($0.name), shown($0.value)) })
        case .items(let items):
            table(items.enumerated().map { ("\($0.offset)", shown($0.element)) })
        case .scored(let items):
            table(items.map { ($0.score.formatted(.number.grouping(.never)), shown($0.member)) })
        case .entries(let entries):
            table(entries.map { entry in
                (entry.id, entry.fields.map { "\(shown($0.name)): \(shown($0.value))" }.joined(separator: "\n"))
            })
        case .unsupported:
            Text("This type of value is not shown.").foregroundStyle(.secondary)
        }
    }

    /// One row's text; all of it is in what Copy gives.
    private func shown(_ text: RedisText) -> String {
        let start = String(text.text.prefix(2000))
        return start + (text.cut || start.count < text.text.count ? "…" : "") + (text.binary ? "  (binary)" : "")
    }

    private func table(_ rows: [(String, String)]) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(row.0).foregroundStyle(.secondary).frame(width: 140, alignment: .leading).lineLimit(2)
                    Text(row.1).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }
                .font(.system(.body, design: .monospaced))
                .padding(.vertical, 4)
                BambooRule()
            }
        }
    }
}
