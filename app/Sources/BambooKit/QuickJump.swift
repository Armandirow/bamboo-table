import Foundation

public enum JumpTarget: Equatable, Hashable, Sendable {
    case group(UUID)
    case tab(UUID)
}

public struct JumpItem: Identifiable, Sendable {
    public let target: JumpTarget
    public let title: String
    public let subtitle: String
    public var id: JumpTarget { target }
}

/// Groups and tabs matching every word of `query`; titles starting with the query come first.
public func jumpItems(_ workspace: Workspace, query: String) -> [JumpItem] {
    func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
    }
    let all = workspace.groups.flatMap { group in
        [JumpItem(target: .group(group.id), title: group.name, subtitle: "Group")]
            + workspace.tabs(in: group.id).map {
                JumpItem(target: .tab($0.id), title: $0.title, subtitle: group.name)
            }
    }
    let needle = fold(query).trimmingCharacters(in: .whitespacesAndNewlines)
    let words = needle.split(whereSeparator: \.isWhitespace)
    let matches = all.filter { item in
        let title = fold(item.title), subtitle = fold(item.subtitle)
        return words.allSatisfy { title.contains($0) || subtitle.contains($0) }
    }
    guard !needle.isEmpty else { return matches }
    return matches.filter { fold($0.title).hasPrefix(needle) } + matches.filter { !fold($0.title).hasPrefix(needle) }
}

extension Workspace {
    /// A group opens on its first tab, or is only expanded when it has none.
    public mutating func jump(to target: JumpTarget) {
        switch target {
        case .tab(let id):
            selectTab(id)
        case .group(let id):
            if let first = tabs(in: id).first {
                selectTab(first.id)
            } else if groups.first(where: { $0.id == id })?.isCollapsed == true {
                toggleCollapsed(id)
            }
        }
    }
}
