import BambooCore
import Foundation

/// Failed jobs of one queue that failed for the same reason.
public struct FailureGroup: Identifiable, Equatable, Sendable {
    public let id: String
    public let queue: String
    /// The newest job's own words.
    public let message: String
    public let count: Int
    public let lastMs: UInt64?
    public let newestJob: String
}

/// The failed jobs of one queue.
public struct QueueFailures: Identifiable, Equatable, Sendable {
    public let queue: String
    public let total: Int
    /// How many of them were read, newest first.
    public let read: Int
    public let groups: [FailureGroup]
    public var id: String { queue }
}

/// Groups jobs, given newest first, by their error with ids, numbers and addresses left out.
public func failureGroups(queue: String, jobs: [JobSummary]) -> [FailureGroup] {
    var order: [String] = []
    var found: [String: [JobSummary]] = [:]
    for job in jobs where !job.missing {
        let reason = failurePattern(job.error ?? "")
        if found[reason] == nil { order.append(reason) }
        found[reason, default: []].append(job)
    }
    return order.compactMap { reason in
        guard let jobs = found[reason], let newest = jobs.first else { return nil }
        let message = newest.error.flatMap { $0.isEmpty ? nil : $0 } ?? "No reason given"
        return FailureGroup(id: "\(queue)\n\(reason)", queue: queue, message: message, count: jobs.count,
                            lastMs: newest.finishedMs ?? newest.createdMs, newestJob: newest.id)
    }
    .sorted { $0.count > $1.count }
}

func failurePattern(_ message: String) -> String {
    message
        .replacing(/[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}/, with: "…")
        .replacing(/[^\s<>"'@]+@[^\s<>"'@]+/, with: "…")
        .replacing(/\b(?=[a-fA-F]*[0-9])[0-9a-fA-F]{8,}\b/, with: "…")
        .replacing(/[0-9]+/, with: "…")
}
