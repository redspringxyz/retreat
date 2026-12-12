import Foundation
import RetreatCore

/// A ``CommitmentAuthorityClient`` backed by an XPC connection to the
/// privileged daemon.
///
/// Holds no Commitment state: every answer comes from the daemon, which is the
/// sole local authority (ADR 0017, stories 78–79). A dropped connection is a
/// display problem, never an enforcement one — the next call reconnects.
public final class XPCCommitmentAuthorityClient: NSObject, CommitmentAuthorityClient,
    @unchecked Sendable
{
    /// Where to connect. Anonymous endpoints exist for in-process tests over
    /// `NSXPCListener.anonymous()`; production always uses the Mach service.
    public enum Endpoint {
        case machService(String)
        case anonymous(NSXPCListenerEndpoint)
    }

    private let endpoint: Endpoint
    private let requirement: CodeSigningRequirement?
    private let deadlines: DaemonCallDeadlines
    private let wait: @Sendable (Duration) async throws -> Void
    private let lock = NSLock()
    private var liveConnection: NSXPCConnection?
    private var connectionID: UUID?
    private var subscribers: [UUID: AsyncStream<DaemonStatus>.Continuation] = [:]

    /// - Parameters:
    ///   - endpoint: defaults to the daemon's privileged Mach service.
    ///   - codeSigningRequirement: the requirement to demand of the daemon.
    ///     Deliberately has no default, so no caller reaches an unverified
    ///     daemon by omission; pass `nil` only for the development loop and
    ///     in-process tests. See ``CodeSigningRequirement`` for the issue #8
    ///     hardening note.
    ///   - deadlines: how long each kind of call waits before it treats silence
    ///     as no answer (``DaemonCallDeadlines``, issue #76). The privileged
    ///     uninstaller passes ``DaemonCallDeadlines/uninstaller``.
    ///   - wait: how a deadline is measured. Injected so the deadline can be
    ///     tested without spending real seconds; production sleeps.
    public init(
        endpoint: Endpoint = .machService(RetreatDaemonService.machServiceName),
        codeSigningRequirement: CodeSigningRequirement?,
        deadlines: DaemonCallDeadlines = .default,
        wait: @escaping @Sendable (Duration) async throws -> Void = {
            try await Task.sleep(for: $0)
        }
    ) {
        self.endpoint = endpoint
        self.requirement = codeSigningRequirement
        self.deadlines = deadlines
        self.wait = wait
        super.init()
    }

    /// Drops the connection and finishes every status stream.
    public func close() {
        let (connection, continuations) = lock.withLock {
            let result = (liveConnection, Array(subscribers.values))
            liveConnection = nil
            connectionID = nil
            subscribers.removeAll()
            return result
        }
        connection?.invalidate()
        for continuation in continuations { continuation.finish() }
    }

    // MARK: - CommitmentAuthorityClient

    public func status() async throws -> DaemonStatus {
        try await call(within: deadlines.ordinary) { proxy, reply in proxy.status(reply: reply) }
    }

    @discardableResult
    public func maintenance(_ request: MaintenanceRequest) async throws -> DaemonStatus {
        let current = try await status()
        guard current.compatibility?.isCompatibleWithClient == true,
            current.compatibility?.capabilities.contains("maintenance") == true else {
            throw DaemonError.internalFailure(detail: "The background item needs to be updated.")
        }
        let payload = try encode(request)
        return try await call(within: deadlines.ordinary) { proxy, reply in
            proxy.maintenance(request: payload, reply: reply)
        }
    }

    public func activate(_ request: ActivationRequest) async throws -> DaemonStatus {
        try await command(request) { proxy, payload, reply in
            proxy.activate(request: payload, reply: reply)
        }
    }

    public func strengthen(_ addition: ScopeAddition) async throws -> DaemonStatus {
        try await command(addition) { proxy, payload, reply in
            proxy.strengthen(request: payload, reply: reply)
        }
    }

    public func extend(to newEndTime: ProjectedEndTime) async throws -> DaemonStatus {
        try await command(ExtensionRequest(newEndTime: newEndTime)) { proxy, payload, reply in
            proxy.extend(request: payload, reply: reply)
        }
    }

    /// Never replay an irreversible operation on a missing reply. Only attribute
    /// success to this caller if the daemon confirms this particular write.
    private func command<Payload: Codable & Sendable>(
        _ request: Payload,
        send: @escaping @Sendable (any RetreatDaemonXPCProtocol, Data, @escaping DaemonReply) -> Void
    ) async throws -> DaemonStatus {
        let current = try await status()
        guard current.compatibility?.isCompatibleWithClient == true,
            current.compatibility?.capabilities.contains("commandID") == true
        else {
            throw DaemonError.daemonUnavailable(detail: "The background item needs to be updated.")
        }
        let id = UUID()
        let payload = try encode(CommandEnvelope(commandID: id, payload: request))
        do {
            return try await call(within: deadlines.ordinary) { proxy, reply in
                send(proxy, payload, reply)
            }
        } catch let error as DaemonError {
            switch error {
            case .daemonDidNotAnswer, .daemonUnavailable:
                if let confirmed = try? await status(), confirmed.lastCommandID == id {
                    return confirmed
                }
            default: break
            }
            throw error
        }
    }

    public func validateEnforcement() async throws -> DaemonStatus {
        try await call(within: deadlines.enforcementValidation) { proxy, reply in
            proxy.validateEnforcement(reply: reply)
        }
    }

    public func acknowledgeExpiry() async throws -> DaemonStatus {
        try await call(within: deadlines.ordinary) { proxy, reply in
            proxy.acknowledgeExpiry(reply: reply)
        }
    }

    public func armFilterConfiguration() async throws -> DaemonStatus {
        try await call(within: deadlines.ordinary) { proxy, reply in
            proxy.armFilterConfiguration(reply: reply)
        }
    }

    /// Announces this process as a Retreat user interface on the live
    /// connection.
    ///
    /// Presence is scoped to that connection, so it survives exactly as long as
    /// this client keeps one — and a connection that dies takes the presence
    /// with it, which is what ``close()`` and process death both do.
    public func announceUserInterface() async throws -> DaemonStatus {
        try await call(within: deadlines.ordinary) { proxy, reply in
            proxy.announceUserInterface(reply: reply)
        }
    }

    public func statusChanges() -> AsyncStream<DaemonStatus> {
        let (stream, continuation) = AsyncStream<DaemonStatus>.makeStream(
            bufferingPolicy: .bufferingNewest(8)
        )
        let id = UUID()
        lock.withLock { subscribers[id] = continuation }
        continuation.onTermination = { [weak self] _ in
            guard let self else { return }
            lock.withLock { subscribers[id] = nil }
        }

        Task { [weak self] in
            guard let self else {
                continuation.finish()
                return
            }
            // Subscribing replies with the status at subscription time, so a
            // surface that only observes the stream still renders immediately.
            //
            // The deadline bounds *this request* and nothing else. What follows
            // is a long-lived push: the daemon calls back into this connection's
            // exported object for as long as the connection lives, and those
            // pushes are not requests and are never timed out. Bounding the
            // subscribe call is what stops a surface hanging on a daemon that
            // took the subscription and never acknowledged it.
            do {
                continuation.yield(
                    try await call(within: deadlines.ordinary) { proxy, reply in
                        proxy.subscribeToStatusChanges(reply: reply)
                    }
                )
            } catch {
                // A subscription that could never be established is the same
                // situation as one that died: nothing will ever arrive on this
                // stream. Finishing says so, so a consumer that reconnects gets
                // the chance to (ticket 0014's ``DaemonSession``) rather than
                // waiting forever on a daemon that was not there.
                continuation.finish()
            }
        }
        return stream
    }

    // MARK: - Connection

    private func encode<Value: Encodable>(_ value: Value) throws -> Data {
        do {
            return try DaemonWireCoding.encode(value)
        } catch {
            throw DaemonError.internalFailure(detail: "Could not encode a daemon request.")
        }
    }

    /// Returns the live connection, creating one if needed.
    ///
    /// - Throws: ``DaemonError/notAuthorized`` when a code-signing requirement
    ///   was configured and could not be established — an unverified daemon is
    ///   not talked to at all.
    private func connection() throws -> NSXPCConnection {
        try lock.withLock {
            if let existing = liveConnection { return existing }
            let created: NSXPCConnection =
                switch endpoint {
                case .machService(let name):
                    NSXPCConnection(machServiceName: name, options: .privileged)
                case .anonymous(let listenerEndpoint):
                    NSXPCConnection(listenerEndpoint: listenerEndpoint)
                }
            created.remoteObjectInterface = .retreatDaemon()
            created.exportedInterface = .retreatDaemonClient()
            let id = UUID()
            created.exportedObject = StatusChangeReceiver { [weak self] status in
                self?.deliver(status, from: id)
            }
            guard created.applyRetreatCodeSigningRequirement(requirement) else {
                created.invalidate()
                throw DaemonError.notAuthorized
            }
            created.invalidationHandler = { [weak self] in self?.forgetConnection(id) }
            created.interruptionHandler = { [weak self] in self?.forgetConnection(id) }
            created.resume()
            liveConnection = created
            connectionID = id
            return created
        }
    }

    /// Forgets a connection that died, and ends the status streams that were
    /// riding on it.
    ///
    /// Finishing the stream is the honest signal: the daemon's pushes stop when
    /// its connection goes, and a surface that kept observing a silent stream
    /// would show stale state — exactly what must not happen when the daemon
    /// restarts (ADR 0013). A consumer that wants to keep watching calls
    /// ``statusChanges()`` again; ticket 0014 owns that reopen behaviour.
    private func forgetConnection(_ id: UUID) {
        let continuations = lock.withLock { () -> [AsyncStream<DaemonStatus>.Continuation] in
            guard connectionID == id else { return [] }
            liveConnection = nil
            connectionID = nil
            let ending = Array(subscribers.values)
            subscribers.removeAll()
            return ending
        }
        for continuation in continuations { continuation.finish() }
    }

    private func deliver(_ status: DaemonStatus, from id: UUID) {
        let continuations = lock.withLock { connectionID == id ? Array(subscribers.values) : [] }
        for continuation in continuations { continuation.yield(status) }
    }

    /// Bridges one reply-block XPC call into `async`, mapping every failure —
    /// including a connection that dies mid-request, and one that answers
    /// nothing at all — into a typed ``DaemonError``.
    ///
    /// **The deadline runs beside the request, not around it.** A structured
    /// race (a task group, `withTaskCancellation`) cannot help here: the XPC
    /// reply block is not cancellable, so the child task holding the
    /// continuation would stay suspended forever against a daemon that never
    /// answers, and the group would wait for it — the same hang, one level up.
    /// Instead one watcher sleeps for the deadline and finishes the *same*
    /// pending reply the daemon would have; whichever arrives first wins, and
    /// the loser is dropped.
    ///
    /// **A deadline does not touch the connection.** Nothing here invalidates
    /// or forgets it, deliberately: presence rides the connection (ticket 0014),
    /// so tearing it down because one call was slow would disarm the filter
    /// underneath a daemon that is alive and merely busy. A client-side wait is
    /// the client's business; enforcement is the daemon's.
    private func call(
        within deadline: Duration,
        _ body: @escaping @Sendable (any RetreatDaemonXPCProtocol, @escaping DaemonReply) -> Void
    ) async throws -> DaemonStatus {
        let connection = try connection()
        let pending = PendingReply()

        let watcher = Task { [wait] in
            // However the wait ends, the answer is the same. A wait that was
            // cancelled is the reply having already won, and finishing a reply
            // that is already settled is dropped — so there is no path where a
            // wait that ended unexpectedly leaves the call unbounded again.
            try? await wait(deadline)
            pending.finish(
                .failure(DaemonError.daemonDidNotAnswer(afterSeconds: deadline.inSeconds))
            )
        }
        defer { watcher.cancel() }

        let data: Data = try await withCheckedThrowingContinuation { continuation in
            // Attached first, and after a deadline that already expired it
            // resumes immediately — the watcher can beat the attachment when the
            // wait is a test's rather than a sleep.
            pending.attach(continuation)
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                pending.finish(.failure(DaemonError.mapping(error)))
            }
            guard let daemon = proxy as? any RetreatDaemonXPCProtocol else {
                let detail = "The daemon proxy is unavailable."
                pending.finish(.failure(DaemonError.daemonUnavailable(detail: detail)))
                return
            }
            body(daemon) { replyData, error in
                if let error {
                    pending.finish(.failure(DaemonError.mapping(error)))
                } else if let replyData {
                    pending.finish(.success(replyData))
                } else {
                    pending.finish(
                        .failure(DaemonError.internalFailure(detail: "Empty daemon reply."))
                    )
                }
            }
        }
        do {
            guard lock.withLock({ liveConnection === connection }) else {
                throw DaemonError.daemonUnavailable(detail: "The connection changed during the request.")
            }
            return try DaemonWireCoding.decode(DaemonStatus.self, from: data)
        } catch let error as DaemonError {
            throw error
        } catch {
            throw DaemonError.internalFailure(detail: "Could not decode the daemon status.")
        }
    }
}

/// The object the daemon calls back into when the authority state changes.
private final class StatusChangeReceiver: NSObject, RetreatDaemonClientXPCProtocol {
    private let handler: @Sendable (DaemonStatus) -> Void

    init(handler: @escaping @Sendable (DaemonStatus) -> Void) {
        self.handler = handler
        super.init()
    }

    func daemonStatusChanged(status: Data) {
        guard let decoded = try? DaemonWireCoding.decode(DaemonStatus.self, from: status) else {
            return
        }
        handler(decoded)
    }
}

/// One in-flight request, settled exactly once by whichever of three things
/// arrives first: the daemon's reply, an XPC error, or the call's deadline.
///
/// The first result wins and the rest are dropped. XPC can deliver a reply *and*
/// an error for the same request when a connection dies mid-flight — and a
/// deadline can expire a moment before a slow answer lands — and resuming a
/// continuation twice would trap.
private final class PendingReply: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, any Error>?
    private var settled: Result<Data, any Error>?
    private var isFinished = false

    /// Hands over the caller's continuation, delivering a result that already
    /// arrived. Called once, before the request goes out.
    func attach(_ continuation: CheckedContinuation<Data, any Error>) {
        let ready: Result<Data, any Error>? = lock.withLock {
            guard let settled else {
                self.continuation = continuation
                return nil
            }
            self.settled = nil
            return settled
        }
        if let ready { continuation.resume(with: ready) }
    }

    func finish(_ result: Result<Data, any Error>) {
        let waiting: CheckedContinuation<Data, any Error>? = lock.withLock {
            guard !isFinished else { return nil }
            isFinished = true
            guard let continuation else {
                settled = result
                return nil
            }
            self.continuation = nil
            return continuation
        }
        waiting?.resume(with: result)
    }
}
