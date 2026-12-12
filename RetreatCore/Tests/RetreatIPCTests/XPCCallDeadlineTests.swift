import Foundation
import RetreatCore
import Testing

@testable import RetreatIPC

/// Issue #76: a Mach service that launchd has registered but whose daemon
/// cannot spawn accepts the connection and answers nothing, and
/// `NSXPCConnection` has no call timeout — so every call queued forever.
///
/// The repro shape here is exactly that: a real `NSXPCConnection` over an
/// anonymous listener whose exported object takes each request and never calls
/// its reply block. What the deadline must produce is *no answer* — never a
/// verdict Retreat made up, and never permission.
@Suite("A daemon that never answers is no answer, in bounded time (issue #76)")
struct XPCCallDeadlineTests {
    /// A daemon that takes every request and holds its reply block.
    ///
    /// It can be told to answer later, which is how "the reply arrived just
    /// before the deadline" is written without racing a real clock.
    final class SilentDaemon: NSObject, RetreatDaemonXPCProtocol, NSXPCListenerDelegate,
        @unchecked Sendable
    {
        private let lock = NSLock()
        private var held: [DaemonReply] = []
        private var connections: [NSXPCConnection] = []

        /// One element per request the daemon has taken, so a test can wait for
        /// the call to be in flight rather than guessing at it.
        let arrivals: AsyncStream<Void>
        private let announce: AsyncStream<Void>.Continuation

        override init() {
            (arrivals, announce) = AsyncStream.makeStream()
            super.init()
        }

        var callCount: Int { lock.withLock { held.count } }

        /// Answers everything taken so far with an idle status.
        func answerEverything(observedAt: Date) {
            let payload = try! DaemonWireCoding.encode(
                DaemonStatus(observedAt: observedAt, commitment: .idle)
            )
            let replies = lock.withLock {
                let taken = held
                held = []
                return taken
            }
            for reply in replies { reply(payload, nil) }
        }

        func listener(
            _ listener: NSXPCListener,
            shouldAcceptNewConnection connection: NSXPCConnection
        ) -> Bool {
            connection.exportedInterface = .retreatDaemon()
            connection.exportedObject = self
            connection.remoteObjectInterface = .retreatDaemonClient()
            connection.resume()
            lock.withLock { connections.append(connection) }
            return true
        }

        private func take(_ reply: @escaping DaemonReply) {
            lock.withLock { held.append(reply) }
            announce.yield()
        }

        func maintenance(request: Data, reply: @escaping DaemonReply) { take(reply) }
        private var responseMode: Bool?
        private var commandID: UUID?
        private var receivedCommands = 0
        var commandCount: Int { lock.withLock { receivedCommands } }

        func simulateLostReply(matching: Bool) {
            lock.withLock { responseMode = matching }
        }

        func status(reply: @escaping DaemonReply) {
            let (mode, id) = lock.withLock { (responseMode, commandID) }
            guard let mode else { take(reply); return }
            let status = DaemonStatus(
                observedAt: .now, commitment: .idle, lastCommandID: mode ? id : UUID(),
                compatibility: DaemonCompatibility())
            reply(try? DaemonWireCoding.encode(status), nil)
        }

        func activate(request: Data, reply: @escaping DaemonReply) {
            let envelope = try? DaemonWireCoding.decode(CommandEnvelope<ActivationRequest>.self, from: request)
            lock.withLock {
                receivedCommands += 1
                commandID = envelope?.commandID
            }
            take(reply)
        }
        func strengthen(request: Data, reply: @escaping DaemonReply) { take(reply) }
        func extend(request: Data, reply: @escaping DaemonReply) { take(reply) }
        func subscribeToStatusChanges(reply: @escaping DaemonReply) { take(reply) }
        func validateEnforcement(reply: @escaping DaemonReply) { take(reply) }
        func acknowledgeExpiry(reply: @escaping DaemonReply) { take(reply) }
        func armFilterConfiguration(reply: @escaping DaemonReply) { take(reply) }
        func announceUserInterface(reply: @escaping DaemonReply) { take(reply) }
    }

    /// A silent daemon behind a live anonymous listener, torn down together.
    final class Harness {
        let daemon = SilentDaemon()
        let listener = NSXPCListener.anonymous()

        init() {
            listener.delegate = daemon
            listener.resume()
        }

        /// - Parameter wait: how the client measures its deadline. Tests supply
        ///   one that spends no real time.
        func client(
            deadlines: DaemonCallDeadlines = .default,
            wait: @escaping @Sendable (Duration) async throws -> Void
        ) -> XPCCommitmentAuthorityClient {
            XPCCommitmentAuthorityClient(
                endpoint: .anonymous(listener.endpoint),
                codeSigningRequirement: nil,
                deadlines: deadlines,
                wait: wait
            )
        }

        func tearDown() { listener.invalidate() }
    }

    /// A wait that ends only when a test opens it, so "the deadline has not
    /// expired yet" is a state a test can hold still rather than a race.
    actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiting.append($0) }
        }

        func open() {
            isOpen = true
            for continuation in waiting { continuation.resume() }
            waiting = []
        }
    }

    /// Records what each call asked to wait for.
    final class RecordedWaits: @unchecked Sendable {
        private let lock = NSLock()
        private var requested: [Duration] = []

        func record(_ duration: Duration) { lock.withLock { requested.append(duration) } }
        var all: [Duration] { lock.withLock { requested } }
    }

    /// The bug itself: before the deadline this call never returned at all.
    @Test("A missing command reply is reconciled exactly once by ID", .timeLimit(.minutes(1)),
          arguments: [true, false])
    func lostReply(matching: Bool) async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        harness.daemon.simulateLostReply(matching: matching)
        let client = harness.client(deadlines: .init(ordinary: .seconds(1))) {
            try await Task.sleep(for: $0)
        }
        defer { client.close() }
        let request = ActivationRequest(
            selection: .allWebsites, collectionSnapshot: [Website(domain: Domain("example.com")!)],
            duration: CommitmentDuration.hours(1)!)
        let result = Task { try await client.activate(request) }
        if matching {
            let status = try await result.value
            #expect(status.lastCommandID != nil)
        } else {
            await #expect(throws: DaemonError.daemonDidNotAnswer(afterSeconds: 1)) {
                try await result.value
            }
        }
        #expect(harness.daemon.commandCount == 1)
        harness.daemon.answerEverything(observedAt: .now)
    }

    @Test("A call the daemon never answers reaches its deadline", .timeLimit(.minutes(1)))
    func anUnansweredCallReachesItsDeadline() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let client = harness.client(wait: { _ in })
        defer { client.close() }

        await #expect(throws: DaemonError.daemonDidNotAnswer(afterSeconds: 5)) {
            try await client.status()
        }
    }

    /// No answer is its own thing. It is not the daemon refusing (nothing was
    /// decided), and it is not the daemon being unreachable (the connection was
    /// accepted) — and it routes nowhere, because a Commitment Retreat was never
    /// told about cannot be strengthened instead.
    @Test("No answer is distinct from a refusal and from an unreachable daemon")
    func noAnswerIsItsOwnError() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let client = harness.client(wait: { _ in })
        defer { client.close() }

        var thrown: DaemonError?
        do {
            _ = try await client.status()
        } catch let error as DaemonError {
            thrown = error
        }

        let error = try #require(thrown)
        #expect(error == .daemonDidNotAnswer(afterSeconds: 5))
        #expect(error != .daemonUnavailable(detail: "not installed"))
        #expect(error != .notAuthorized)
        #expect(error.routesToStrengthening == false)
        #expect(error.diagnosticDescription.contains("did not answer"))
    }

    /// The uninstaller's whole fallback depends on this: `try? await status()`
    /// has to *end* with nothing, so the root-owned record on disk can decide
    /// (`uninstallThenExit`, story 61). A `nil` status refuses.
    @Test("A deadline leaves the uninstaller with no status, which refuses")
    func aDeadlineLeavesTheUninstallerWithNoStatus() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let client = harness.client(deadlines: .uninstaller, wait: { _ in })
        defer { client.close() }

        let status = try? await client.status()

        #expect(status == nil)
        #expect(UninstallGate.ruling(for: status) == .refused(.enforcementStateUnknown))
    }

    /// Each kind of call brings its own deadline, and the end-to-end check's is
    /// far longer than a status query's — a check that legitimately takes tens
    /// of seconds must not be turned into a no-answer by a deadline meant for an
    /// instant reply.
    @Test("Validation waits far longer than an ordinary call")
    func validationWaitsLongerThanAnOrdinaryCall() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let waits = RecordedWaits()
        let client = harness.client(wait: { waits.record($0) })
        defer { client.close() }

        _ = try? await client.status()
        _ = try? await client.validateEnforcement()

        #expect(waits.all == [DaemonCallDeadlines.default.ordinary, .seconds(30)])
        #expect(DaemonCallDeadlines.default.enforcementValidation > .seconds(15))
        #expect(DaemonCallDeadlines.uninstaller.ordinary < DaemonCallDeadlines.default.ordinary)
    }

    /// A reply that beats the deadline wins, even when the deadline expires a
    /// moment later — the late watcher must not turn an answered call into a
    /// no-answer, or trap by resuming twice.
    @Test("A reply that arrives before the deadline wins", .timeLimit(.minutes(1)))
    func aReplyThatArrivesInTimeWins() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let gate = Gate()
        let client = harness.client(wait: { _ in await gate.wait() })
        defer { client.close() }

        let observedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let daemon = harness.daemon
        let answering = Task {
            for await _ in daemon.arrivals { daemon.answerEverything(observedAt: observedAt) }
        }
        defer { answering.cancel() }

        let status = try await client.status()
        #expect(status.observedAt == observedAt)
        #expect(status.commitment == .idle)

        // The deadline expires now, with the call long since settled: the late
        // watcher finishes a reply that is already settled, which must be
        // dropped rather than resuming the continuation a second time (that
        // would trap, and take this test process with it).
        await gate.open()
        for _ in 0..<8 { await Task.yield() }
        #expect(status.observedAt == observedAt)
    }

    /// A deadline is the client's business and must not take the connection with
    /// it: presence rides the connection (ticket 0014), so a call that timed out
    /// against a busy daemon must leave the next one — and the filter arming
    /// that announcement holds up — exactly where they were.
    @Test("A deadline does not tear down the connection", .timeLimit(.minutes(1)))
    func aDeadlineLeavesTheConnectionAlone() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let gate = Gate()
        let expired = RecordedWaits()
        // The first call's deadline expires at once; every later call waits on
        // the gate, so only the first one can time out.
        let client = harness.client(wait: { duration in
            let isFirst = expired.all.isEmpty
            expired.record(duration)
            guard isFirst else { return await gate.wait() }
        })
        defer { client.close() }

        await #expect(throws: DaemonError.daemonDidNotAnswer(afterSeconds: 5)) {
            try await client.status()
        }

        // The daemon starts answering only now, so the call above could not
        // have been answered — and it answers everything from here on, which
        // includes the request that timed out (its reply is dropped) and the
        // announcement below.
        let observedAt = Date(timeIntervalSinceReferenceDate: 800_000_000)
        let daemon = harness.daemon
        let answering = Task {
            for await _ in daemon.arrivals { daemon.answerEverything(observedAt: observedAt) }
        }
        defer { answering.cancel() }

        let status = try await client.announceUserInterface()
        #expect(status.observedAt == observedAt)
        await gate.open()
    }

    /// The pushes a subscription carries are not requests, and the deadline that
    /// bounds the subscribe call must not reach them. A subscription whose
    /// opening request is never answered finishes — the same honest signal a
    /// connection that died gives — rather than hanging the surface.
    @Test("A subscription nobody answers finishes rather than waiting", .timeLimit(.minutes(1)))
    func anUnansweredSubscriptionFinishes() async throws {
        let harness = Harness()
        defer { harness.tearDown() }
        let client = harness.client(wait: { _ in })
        defer { client.close() }

        var updates = client.statusChanges().makeAsyncIterator()
        #expect(await updates.next() == nil)
    }
}
