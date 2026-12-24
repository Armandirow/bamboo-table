@preconcurrency import BambooCore
import Foundation
import Observation

/// A connection held for a tab.
@MainActor protocol LiveSession: AnyObject {
    /// Changes not written yet, which closing would lose.
    var pendingCount: Int { get }
    /// A change is on its way to the server.
    var isWriting: Bool { get }
    var idle: IdleClock { get }
    /// Closes the connection and keeps what is on screen. The next request opens it again.
    func sleep() async
    func close() async
}

extension LiveSession {
    var isWriting: Bool { false }
}

/// How a tab's connection is.
public enum TabLink: Sendable {
    /// Not opened yet, being opened, or closed for inactivity.
    case closed
    case open
    /// Could not be opened, or was lost.
    case failed
}

/// A tab's own connection, as opposed to Claude's.
@MainActor protocol TabConnection: LiveSession {
    /// Told how the connection is whenever that may have changed.
    var onLink: ((TabLink) -> Void)? { get set }
}

extension TabSession: TabConnection {}

/// What the column beside a Redis tab lists.
public enum RedisSide: Sendable { case queues, failed, keys }

/// One tab's Redis connection and what it is looking at. Nothing here changes the server.
@MainActor @Observable
public final class RedisTabSession: TabConnection {
    public enum State: Equatable {
        case connecting, ready
        case failed(String)
    }

    public static let jobsPerPage = 50
    private static let keyStep = 10_000

    public let config: RedisConfig
    public let prefix: String
    public private(set) var state = State.connecting {
        didSet { tellLink() }
    }
    /// Set when the connection was opened again after being closed for inactivity.
    public var closedForInactivity = false
    public var side = RedisSide.queues
    /// The last failure that left the connection usable.
    public var errorMessage: String?

    public private(set) var queues: [String] = []
    public private(set) var isLoadingQueues = false
    public private(set) var counts: [String: [JobState: Int]] = [:]
    public private(set) var queue: String?
    public private(set) var jobState = JobState.waiting
    public private(set) var jobs: [JobSummary] = []
    public private(set) var page = 0
    public private(set) var jobID: String?
    public private(set) var job: JobDetail?
    /// The selected job was removed before it could be read.
    public private(set) var jobGone = false
    public var autoRefresh = false

    /// Failed jobs grouped by reason, for the queues that have some.
    public private(set) var failures: [QueueFailures] = []
    public private(set) var isLoadingFailures = false
    /// How many of a queue's newest failed jobs are read to group them.
    static let failuresRead = 200

    public var keyFilter = ""
    public private(set) var keys: [Data] = []
    public private(set) var keysPaused = false
    public private(set) var isScanning = false
    public private(set) var hasScannedKeys = false
    public private(set) var selectedKey: Data?
    public private(set) var keyDetail: KeyDetail?
    public private(set) var keyGone = false

    var pendingCount: Int { 0 }

    @ObservationIgnored private let connector: RedisConnector
    @ObservationIgnored private var service: (any RedisService)? {
        didSet { tellLink() }
    }
    @ObservationIgnored var onLink: ((TabLink) -> Void)?
    @ObservationIgnored private var started = false
    @ObservationIgnored let idle = IdleClock()
    @ObservationIgnored private let sleeper = Sleeper<any RedisService>()
    @ObservationIgnored private var closed = false
    // Bumped when what is wanted changes, so late answers are thrown away and old scans stop.
    @ObservationIgnored private var queuesAsked = 0
    @ObservationIgnored private var jobsAsked = 0
    @ObservationIgnored private var jobAsked = 0
    @ObservationIgnored private var failuresAsked = 0
    @ObservationIgnored private var keysAsked = 0
    @ObservationIgnored private var keyAsked = 0

    @ObservationIgnored private var cursor: UInt64 = 0
    @ObservationIgnored private var found: Set<Data> = []
    @ObservationIgnored private var keyLimit = 0
    @ObservationIgnored private var scannedPattern = "*"

    public init(config: RedisConfig, prefix: String, connector: @escaping RedisConnector) {
        self.config = config
        self.prefix = prefix
        self.connector = connector
    }

    public func connect() async {
        guard !started else { return }
        await reconnect()
    }

    public func reconnect() async {
        started = true
        idle.begin()
        defer { idle.end() }
        sleeper.forget()
        closedForInactivity = false
        state = .connecting
        errorMessage = nil
        forget()
        await dropService()
        do {
            let service = try await connector(config)
            guard !closed else { return await service.close() }
            self.service = service
            state = .ready
        } catch {
            state = .failed(message(of: error))
            return
        }
        await loadQueues()
    }

    public func close() async {
        closed = true
        sleeper.forget()
        forget()
        await dropService()
    }

    private func forget() {
        queuesAsked += 1
        jobsAsked += 1
        jobAsked += 1
        keysAsked += 1
        keyAsked += 1
        failuresAsked += 1
        (failures, isLoadingFailures) = ([], false)
        isLoadingQueues = false
        (queues, counts, queue, jobs, page, jobID, job, jobGone) = ([], [:], nil, [], 0, nil, nil, false)
        (keys, keysPaused, isScanning, hasScannedKeys) = ([], false, false, false)
        (selectedKey, keyDetail, keyGone) = (nil, nil, false)
    }

    func sleep() async {
        guard service != nil, !idle.isBusy else { return }
        sleeper.fallAsleep()
        await dropService()
    }

    /// The connection, opened again if it was closed for inactivity. Nil when there is none to be had.
    private func awake() async -> (any RedisService)? {
        if service == nil {
            await sleeper.wake(connect: { [connector, config] in try await connector(config) },
                               close: { await $0.close() }, opened: { service in
                self.service = service
                self.closedForInactivity = true
            }, failed: { self.state = .failed(message(of: $0)) })
        }
        return service
    }

    private func tellLink() {
        let failed = if case .failed = state { true } else { false }
        onLink?(service != nil ? .open : failed ? .failed : .closed)
    }

    private func dropService() async {
        guard let service else { return }
        self.service = nil
        await service.close()
    }

    /// Runs a request and gives its answer. A lost connection ends the session, anything else is shown.
    private func attempt<T: Sendable>(_ work: (any RedisService) async throws -> T) async -> T? {
        idle.begin()
        defer { idle.end() }
        guard let service = await awake() else { return nil }
        do {
            return try await work(service)
        } catch {
            // After closing or reconnecting, what the old connection says no longer matters.
            guard self.service != nil, !closed else { return nil }
            if case CoreError.ConnectionLost = error {
                await dropService()
                state = .failed(message(of: error))
            } else {
                errorMessage = message(of: error)
            }
            return nil
        }
    }

    // MARK: Queues

    private func loadQueues() async {
        queuesAsked += 1
        let asked = queuesAsked
        isLoadingQueues = true
        defer { if asked == queuesAsked { isLoadingQueues = false } }
        var names: Set<String> = []
        var next: UInt64 = 0
        repeat {
            let from = next
            guard let answer = await attempt({ try await $0.scanQueues(prefix: prefix, cursor: from) }),
                  asked == queuesAsked else { return }
            let new = answer.names.filter { names.insert($0).inserted }
            queues = Set(queues).union(new).sorted()
            for name in new {
                await loadCounts(name)
                guard asked == queuesAsked else { return }
            }
            if queue == nil, let first = new.sorted().first { await select(queue: first) }
            next = answer.cursor
        } while next != 0 && asked == queuesAsked
        guard asked == queuesAsked else { return }
        queues = names.sorted()
        counts = counts.filter { names.contains($0.key) }
        if let queue, !names.contains(queue) {
            self.queue = nil
            (jobs, page, jobID, job, jobGone) = ([], 0, nil, nil, false)
            if let first = queues.first { await select(queue: first) }
        }
    }

    private func loadCounts(_ name: String) async {
        guard let answer = await attempt({ try await $0.queueCounts(prefix: prefix, queue: name) }) else { return }
        counts[name] = Dictionary(answer.map { ($0.state, Int($0.count)) }, uniquingKeysWith: { first, _ in first })
    }

    public func refreshCounts() async {
        let asked = queuesAsked
        for name in queues {
            await loadCounts(name)
            guard asked == queuesAsked else { return }
        }
    }

    public func select(queue name: String) async {
        errorMessage = nil
        queue = name
        jobsAsked += 1
        let asked = jobsAsked
        (jobs, page) = ([], 0)
        clearJob()
        await loadCounts(name)
        guard asked == jobsAsked else { return }
        jobState = (counts[name]?[.failed] ?? 0) > 0 ? .failed : .waiting
        await loadJobs(page: 0)
    }

    public func select(state wanted: JobState) async {
        errorMessage = nil
        jobState = wanted
        (jobs, page) = ([], 0)
        clearJob()
        await loadJobs(page: 0)
    }

    public func show(page wanted: Int) async {
        errorMessage = nil
        await loadJobs(page: max(wanted, 0))
    }

    private func loadJobs(page wanted: Int) async {
        guard let queue else { return }
        jobsAsked += 1
        let (asked, state) = (jobsAsked, jobState)
        let offset = wanted * Self.jobsPerPage
        guard let answer = await attempt({
            try await $0.jobs(prefix: prefix, queue: queue, state: state, offset: offset)
        }), asked == jobsAsked else { return }
        (jobs, page) = (answer, wanted)
    }

    private func clearJob() {
        jobAsked += 1
        (jobID, job, jobGone) = (nil, nil, false)
    }

    public func select(job id: String) async {
        errorMessage = nil
        clearJob()
        jobID = id
        await loadJob()
    }

    private func loadJob() async {
        guard let queue, let id = jobID else { return }
        jobAsked += 1
        let asked = jobAsked
        // A failed request is not a missing job, so the answer is wrapped.
        guard let answer = await attempt({ [try await $0.job(prefix: prefix, queue: queue, id: id)] }),
              asked == jobAsked else { return }
        job = answer.first.flatMap { $0 }
        jobGone = job == nil
    }

    // MARK: Failures

    /// Reads the newest failed jobs of every queue.
    public func loadFailures() async {
        failuresAsked += 1
        let asked = failuresAsked
        isLoadingFailures = true
        defer { if asked == failuresAsked { isLoadingFailures = false } }
        var found: [QueueFailures] = []
        for name in queues {
            await loadCounts(name)
            guard asked == failuresAsked else { return }
            let total = counts[name]?[.failed] ?? 0
            var jobs: [JobSummary] = []
            while jobs.count < min(total, Self.failuresRead) {
                let offset = jobs.count
                guard let page = await attempt({
                    try await $0.jobs(prefix: prefix, queue: name, state: .failed, offset: offset)
                }), asked == failuresAsked else { return }
                // A job that fails meanwhile pushes the others down a page.
                jobs += page.filter { job in !jobs.contains { $0.id == job.id } }
                if page.count < Self.jobsPerPage || jobs.count == offset { break }
            }
            guard !jobs.isEmpty else { continue }
            found.append(QueueFailures(queue: name, total: max(total, jobs.count), read: jobs.count,
                                       groups: failureGroups(queue: name, jobs: jobs)))
        }
        failures = found.sorted { $0.total > $1.total }
    }

    /// Shows a group's queue, on its newest failed job.
    public func open(_ failure: FailureGroup) async {
        side = .queues
        await select(queue: failure.queue)
        guard queue == failure.queue else { return }
        if jobState != .failed { await select(state: .failed) }
        guard queue == failure.queue, jobState == .failed else { return }
        await select(job: failure.newestJob)
    }

    // MARK: Keys

    /// Lists the keys matching the filter, from the start.
    public func scanKeys() async {
        errorMessage = nil
        keysAsked += 1
        (keys, keysPaused, hasScannedKeys) = ([], false, true)
        (found, cursor, keyLimit) = ([], 0, Self.keyStep)
        scannedPattern = pattern(keyFilter)
        await runScan()
    }

    public func continueScan() async {
        guard keysPaused else { return }
        keysAsked += 1
        keysPaused = false
        keyLimit = found.count + Self.keyStep
        await runScan()
    }

    private func runScan() async {
        let (asked, pattern) = (keysAsked, scannedPattern)
        isScanning = true
        defer { if asked == keysAsked { isScanning = false } }
        repeat {
            let from = cursor
            guard let answer = await attempt({ try await $0.scanKeys(pattern: pattern, cursor: from) }),
                  asked == keysAsked else { return }
            cursor = answer.cursor
            let before = found.count
            found.formUnion(answer.keys)
            if found.count > before { keys = found.sorted { $0.lexicographicallyPrecedes($1) } }
            if cursor != 0, found.count > keyLimit {
                keysPaused = true
                return
            }
        } while cursor != 0
    }

    /// Plain text matches anywhere; a `*` means the filter is already a pattern.
    private func pattern(_ filter: String) -> String {
        if filter.isEmpty { return "*" }
        if filter.contains("*") { return filter }
        return "*" + filter.map { "?[]\\".contains($0) ? "\\\($0)" : String($0) }.joined() + "*"
    }

    public func select(key name: Data) async {
        errorMessage = nil
        (selectedKey, keyDetail, keyGone) = (name, nil, false)
        await loadKey(name)
    }

    /// Reads the selected key, keeping what is shown until the answer is here.
    private func loadKey(_ name: Data) async {
        keyAsked += 1
        let asked = keyAsked
        guard let answer = await attempt({ [try await $0.key(name)] }), asked == keyAsked else { return }
        keyDetail = answer.first.flatMap { $0 }
        keyGone = keyDetail == nil
    }

    // MARK: Refresh

    /// What is on screen first; looking for new queues or keys can take long on a large server.
    public func refresh() async {
        errorMessage = nil
        switch side {
        case .queues:
            if let queue {
                await loadCounts(queue)
                await loadJobs(page: page)
                await loadJob()
            }
            await loadQueues()
        case .failed:
            await loadFailures()
        case .keys:
            if let selectedKey { await loadKey(selectedKey) }
            await scanKeys()
        }
    }
}
