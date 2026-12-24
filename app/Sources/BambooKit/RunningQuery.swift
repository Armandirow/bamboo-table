import Foundation

/// The statement of the query view that is on the server now.
public struct RunningQuery: Equatable, Sendable {
    public let sql: String
    public let since: Date
    /// Kill was asked for and the server has not answered yet.
    public internal(set) var isStopping = false
    /// Why the last Kill did not work.
    public internal(set) var problem: String?

    init(sql: String) {
        self.sql = sql
        since = Date()
    }

    mutating func stopping(_ asked: Bool, _ problem: String? = nil) {
        isStopping = asked
        self.problem = problem
    }
}
