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
    private let lock = NSLock()
    private var liveConnection: NSXPCConnection?
    private var subscribers: [UUID: AsyncStream<DaemonStatus>.Continuation] = [:]

    /// - Parameters:
    ///   - endpoint: defaults to the daemon's privileged Mach service.
    ///   - codeSigningRequirement: the requirement to demand of the daemon.
    ///     Deliberately has no default, so no caller reaches an unverified
    ///     daemon by omission; pass `nil` only for the development loop and
    ///     in-process tests. See ``CodeSigningRequirement`` for the issue #8
    ///     hardening note.
    public init(
        endpoint: Endpoint = .machService(RetreatDaemonService.machServiceName),
        codeSigningRequirement: CodeSigningRequirement?
    ) {
        self.endpoint = endpoint
        self.requirement = codeSigningRequirement
        super.init()
    }

    /// Drops the connection and finishes every status stream.
    public func close() {
        let (connection, continuations) = lock.withLock {
            let result = (liveConnection, Array(subscribers.values))
            liveConnection = nil
            subscribers.removeAll()
            return result
        }
        connection?.invalidate()
        for continuation in continuations { continuation.finish() }
    }

    // MARK: - CommitmentAuthorityClient

    public func status() async throws -> DaemonStatus {
        try await call { proxy, reply in proxy.status(reply: reply) }
    }

    public func activate(_ request: ActivationRequest) async throws -> DaemonStatus {
        let payload = try encode(request)
        return try await call { proxy, reply in proxy.activate(request: payload, reply: reply) }
    }

    public func strengthen(_ addition: ScopeAddition) async throws -> DaemonStatus {
        let payload = try encode(addition)
        return try await call { proxy, reply in proxy.strengthen(request: payload, reply: reply) }
    }

    public func extend(to newEndTime: ProjectedEndTime) async throws -> DaemonStatus {
        let payload = try encode(ExtensionRequest(newEndTime: newEndTime))
        return try await call { proxy, reply in proxy.extend(request: payload, reply: reply) }
    }

    public func validateEnforcement() async throws -> DaemonStatus {
        try await call { proxy, reply in proxy.validateEnforcement(reply: reply) }
    }

    /// Announces this process as a Retreat user interface on the live
    /// connection.
    ///
    /// Presence is scoped to that connection, so it survives exactly as long as
    /// this client keeps one — and a connection that dies takes the presence
    /// with it, which is what ``close()`` and process death both do.
    public func announceUserInterface() async throws -> DaemonStatus {
        try await call { proxy, reply in proxy.announceUserInterface(reply: reply) }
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
            do {
                continuation.yield(
                    try await call { proxy, reply in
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
            created.exportedObject = StatusChangeReceiver { [weak self] status in
                self?.deliver(status)
            }
            guard created.applyRetreatCodeSigningRequirement(requirement) else {
                created.invalidate()
                throw DaemonError.notAuthorized
            }
            created.invalidationHandler = { [weak self] in self?.forgetConnection() }
            created.interruptionHandler = { [weak self] in self?.forgetConnection() }
            created.resume()
            liveConnection = created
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
    private func forgetConnection() {
        let continuations = lock.withLock { () -> [AsyncStream<DaemonStatus>.Continuation] in
            liveConnection = nil
            let ending = Array(subscribers.values)
            subscribers.removeAll()
            return ending
        }
        for continuation in continuations { continuation.finish() }
    }

    private func deliver(_ status: DaemonStatus) {
        let continuations = lock.withLock { Array(subscribers.values) }
        for continuation in continuations { continuation.yield(status) }
    }

    /// Bridges one reply-block XPC call into `async`, mapping every failure —
    /// including a connection that dies mid-request — into a typed
    /// ``DaemonError``.
    private func call(
        _ body: @escaping @Sendable (any RetreatDaemonXPCProtocol, @escaping DaemonReply) -> Void
    ) async throws -> DaemonStatus {
        let connection = try connection()
        let data: Data = try await withCheckedThrowingContinuation { continuation in
            let once = ResumeGuard()
            let finish: @Sendable (Result<Data, any Error>) -> Void = { result in
                guard once.claim() else { return }
                continuation.resume(with: result)
            }
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                finish(.failure(DaemonError.mapping(error)))
            }
            guard let daemon = proxy as? any RetreatDaemonXPCProtocol else {
                let detail = "The daemon proxy is unavailable."
                finish(.failure(DaemonError.daemonUnavailable(detail: detail)))
                return
            }
            body(daemon) { replyData, error in
                if let error {
                    finish(.failure(DaemonError.mapping(error)))
                } else if let replyData {
                    finish(.success(replyData))
                } else {
                    finish(.failure(DaemonError.internalFailure(detail: "Empty daemon reply.")))
                }
            }
        }
        do {
            return try DaemonWireCoding.decode(DaemonStatus.self, from: data)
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

/// Guards a continuation against a second resume: XPC can deliver a reply and
/// an error for the same request when a connection dies mid-flight, and
/// resuming twice would trap.
private final class ResumeGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.withLock {
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }
}
