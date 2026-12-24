import Foundation

/// Knows how long a connection has gone unused.
@MainActor final class IdleClock {
    var lastUse = Date()
    private var requests = 0
    private var isChecking = false

    var isBusy: Bool { requests > 0 }

    func begin() {
        requests += 1
        lastUse = Date()
    }

    func end() {
        requests -= 1
        lastUse = Date()
    }

    /// Whether the connection can go: the check says so, and nothing used it meanwhile. One check at a time.
    func staysUnused(during check: () async -> Bool) async -> Bool {
        guard !isChecking else { return false }
        isChecking = true
        defer { isChecking = false }
        let before = lastUse
        return await check() && !isBusy && lastUse == before
    }

    func isIdle(for seconds: TimeInterval, at now: Date) -> Bool {
        !isBusy && now.timeIntervalSince(lastUse) >= seconds
    }
}

/// Opens a connection again after it was closed for inactivity: once, however many requests are waiting.
@MainActor final class Sleeper<Service: Sendable> {
    private(set) var isAsleep = false
    private var waking: Task<Void, Never>?

    func fallAsleep() { isAsleep = true }

    /// The connection is wanted no more, or opened anew: one that is still being opened is closed.
    func forget() {
        isAsleep = false
        waking = nil
    }

    func wake(connect: @escaping @MainActor () async throws -> Service, close: @escaping @MainActor (Service) async -> Void,
              opened: @escaping @MainActor (Service) -> Void, failed: @escaping @MainActor (any Error) -> Void) async {
        guard isAsleep else { return }
        if waking == nil {
            waking = Task {
                do {
                    let service = try await connect()
                    guard isAsleep else { return await close(service) }
                    forget()
                    opened(service)
                } catch {
                    guard isAsleep else { return }
                    forget()
                    failed(error)
                }
            }
        }
        await waking?.value
    }
}
