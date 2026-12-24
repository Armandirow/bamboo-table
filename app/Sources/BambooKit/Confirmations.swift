import BambooCore
import Foundation

/// How many times to ask before something runs.
public enum Confirmations: Int, Codable, CaseIterable, Sendable { case none, once, twice }

/// Who wrote the statement about to run.
public enum StatementAuthor: Sendable { case user, agent }

/// What a group asks before running. Losing data does not depend on it.
public struct ConfirmationLevels: Codable, Equatable, Sendable {
    public var reads: Confirmations
    public var changes: Confirmations

    public init(reads: Confirmations, changes: Confirmations) {
        self.reads = reads
        self.changes = changes
    }

    /// For a group that is not known: asks before anything changes.
    static let careful = ConfirmationLevels(reads: .none, changes: .once)

    /// How many times to ask; nil when it must not run at all.
    public func confirmations(for kind: SqlKind, by author: StatementAuthor) -> Int? {
        switch (kind, author) {
        case (.read, _): reads.rawValue
        case (.change, .user): changes.rawValue
        case (.change, .agent), (.unknown, .agent): max(changes.rawValue, 1)
        case (.removal, .agent): nil
        case (.wideUpdate, _), (.removal, .user), (.unknown, .user): 2
        }
    }
}

/// A statement waiting for the user to allow it. What it asks for is fixed when it is asked.
public struct PendingRun: Equatable, Sendable {
    public let statement: String
    public let review: SqlReview
    /// How many confirmations it takes, and how many it has.
    public let total: Int
    public private(set) var given = 0

    init(statement: String, review: SqlReview, total: Int) {
        self.statement = statement
        self.review = review
        self.total = total
    }

    /// What must be typed for this confirmation to count.
    public var nameToType: String? {
        review.needsName && given == total - 1 ? review.target ?? review.verb : nil
    }

    /// Counts one more confirmation, unless the name typed is wrong. True once it may run.
    mutating func confirm(typed: String) -> Bool {
        if let nameToType, typed.trimmingCharacters(in: .whitespaces) != nameToType { return false }
        given += 1
        return given >= total
    }
}
