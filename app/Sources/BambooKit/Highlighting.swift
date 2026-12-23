import BambooCore
import Foundation

public enum SyntaxStyle: Sendable {
    case keyword, string, number, comment
}

/// What to colour, in UTF-16 units. Names and punctuation stay plain.
public func highlights(_ sql: String) -> [(range: NSRange, style: SyntaxStyle)] {
    let text = sql as NSString
    return sqlTokens(sql: sql).compactMap { token in
        let range = NSRange(location: Int(token.start), length: Int(token.end - token.start))
        let word = text.substring(with: range)
        let style: SyntaxStyle? = switch token.kind {
        case .word: word.first?.isNumber == true ? .number : sqlKeywords.contains(word.uppercased()) ? .keyword : nil
        case .quoted: word.hasPrefix("`") ? nil : .string
        case .comment: .comment
        case .executable, .symbol, .space: nil
        }
        return style.map { (range, $0) }
    }
}
