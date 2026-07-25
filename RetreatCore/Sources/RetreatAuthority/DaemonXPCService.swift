import Foundation
import RetreatCore
import RetreatIPC

/// The daemon's side of the XPC surface: it decodes requests, hands them to
/// ``CommitmentAuthority``, and encodes the reply.
///
/// It contains no rules of its own. Anything a caller could try that would
/// weaken a Commitment is not refused here — it is *unsayable*, because
/// ``RetreatDaemonXPCProtocol`` has no word for it.
public final class DaemonXPCService: NSObject, RetreatDaemonXPCProtocol, NSXPCListenerDelegate,
    @unchecked Sendable
{
    /// Carries an `NSXPCConnection` across a concurrency boundary. The
    /// connection is thread-safe for the one thing done with it here — asking
    /// for `remoteObjectProxy` and pushing a status — but it is not `Sendable`.
    private final class ConnectionBox: @unchecked Sendable {
        let connection: NSXPCConnection

        init(_ connection: NSXPCConnection) {
            self.connection = connection
        }

        /// Pushes a status to this connection's client, if it still has one.
        func push(_ status: DaemonStatus) {
            guard let client = connection.remoteObjectProxy as? RetreatDaemonClientXPCProtocol,
                let encoded = try? DaemonWireCoding.encode(status)
            else { return }
            client.daemonStatusChanged(status: encoded)
        }
    }

    private let authority: CommitmentAuthority
    private let requirement: CodeSigningRequirement?
    private let lock = NSLock()
    private var subscriptions: [ObjectIdentifier: UUID] = [:]

    /// - Parameters:
    ///   - authority: the state owner.
    ///   - codeSigningRequirement: the requirement every connecting client must
    ///     satisfy. Deliberately has no default, so no daemon ends up accepting
    ///     any caller by omission; `nil` accepts any client and is correct only
    ///     for the development loop and in-process tests. See
    ///     ``CodeSigningRequirement`` for the issue #8 hardening note.
    public init(
        authority: CommitmentAuthority,
        codeSigningRequirement: CodeSigningRequirement?
    ) {
        self.authority = authority
        self.requirement = codeSigningRequirement
        super.init()
    }

    // MARK: - NSXPCListenerDelegate

    public func listener(
        _ listener: NSXPCListener,
        shouldAcceptNewConnection newConnection: NSXPCConnection
    ) -> Bool {
        newConnection.exportedInterface = .retreatDaemon()
        newConnection.exportedObject = self
        newConnection.remoteObjectInterface = .retreatDaemonClient()
        guard newConnection.applyRetreatCodeSigningRequirement(requirement) else {
            // A requirement was configured and could not be established, so
            // this connection is refused outright rather than served
            // unverified.
            return false
        }

        let key = ObjectIdentifier(newConnection)
        newConnection.invalidationHandler = { [weak self] in self?.endSubscription(for: key) }
        newConnection.interruptionHandler = { [weak self] in self?.endSubscription(for: key) }
        newConnection.resume()
        return true
    }

    // MARK: - RetreatDaemonXPCProtocol

    public func status(reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in await authority.status() }
    }

    public func activate(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            try await authority.activate(Self.decode(ActivationRequest.self, from: request))
        }
    }

    public func strengthen(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            try await authority.strengthen(Self.decode(ScopeAddition.self, from: request))
        }
    }

    public func extend(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            let decoded = try Self.decode(ExtensionRequest.self, from: request)
            return try await authority.extend(to: decoded.newEndTime)
        }
    }

    public func subscribeToStatusChanges(reply: @escaping DaemonReply) {
        guard let connection = NSXPCConnection.current() else {
            reply(nil, DaemonError.internalFailure(detail: "No current XPC connection.").asNSError)
            return
        }
        let box = ConnectionBox(connection)
        let key = ObjectIdentifier(connection)
        perform(reply: reply) { [weak self, authority] in
            let observer = await authority.addStatusObserver { status in box.push(status) }
            await self?.replaceSubscription(for: key, with: observer, on: authority)
            return await authority.status()
        }
    }

    // MARK: - Subscriptions

    private func replaceSubscription(
        for key: ObjectIdentifier,
        with observer: UUID,
        on authority: CommitmentAuthority
    ) async {
        let previous = lock.withLock { () -> UUID? in
            let previous = subscriptions[key]
            subscriptions[key] = observer
            return previous
        }
        if let previous { await authority.removeStatusObserver(previous) }
    }

    private func endSubscription(for key: ObjectIdentifier) {
        guard let observer = lock.withLock({ subscriptions.removeValue(forKey: key) }) else {
            return
        }
        Task { [authority] in await authority.removeStatusObserver(observer) }
    }

    // MARK: - Plumbing

    private func perform(
        reply: @escaping DaemonReply,
        _ body: @escaping @Sendable () async throws -> DaemonStatus
    ) {
        Task { [weak self] in
            do {
                let status = try await body()
                self?.respond(with: status, to: reply)
            } catch {
                reply(nil, DaemonError.mapping(error).asNSError)
            }
        }
    }

    private func respond(with status: DaemonStatus, to reply: @escaping DaemonReply) {
        do {
            reply(try DaemonWireCoding.encode(status), nil)
        } catch {
            reply(
                nil,
                DaemonError.internalFailure(detail: "Could not encode the daemon status.").asNSError
            )
        }
    }

    private static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws
        -> Value
    {
        do {
            return try DaemonWireCoding.decode(type, from: data)
        } catch {
            // A malformed request is refused, never guessed at — and reported
            // as the caller's problem rather than as a daemon failure.
            throw DaemonError.malformedRequest(detail: "\(Value.self)")
        }
    }
}

extension DaemonXPCService {
    /// Starts listening on the daemon's privileged Mach service and never
    /// returns.
    ///
    /// Used by the `RetreatDaemon` executable's `main.swift`; kept here so the
    /// launchd entry point stays a few lines and everything testable lives in
    /// the package.
    public func listenForever(
        machServiceName: String = RetreatDaemonService.machServiceName
    ) -> Never {
        let listener = NSXPCListener(machServiceName: machServiceName)
        listener.delegate = self
        listener.resume()
        dispatchMain()
    }
}
