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
    private let validator: (any EnforcementValidating)?

    /// Who is told that a presentation process is running, and — by the
    /// connection ending — that one has gone (ticket 0014).
    private let presence: UserInterfacePresence?

    /// Who re-runs the arming decision when a client asks for it now
    /// (``DaemonOperation/armFilterConfiguration``).
    private let filterArming: (any FilterArmingReapplying)?

    private let lock = NSLock()
    private var subscriptions: [ObjectIdentifier: UUID] = [:]

    /// - Parameters:
    ///   - authority: the state owner.
    ///   - codeSigningRequirement: the requirement every connecting client must
    ///     satisfy. Deliberately has no default, so no daemon ends up accepting
    ///     any caller by omission; `nil` accepts any client and is correct only
    ///     for the development loop and in-process tests. See
    ///     ``CodeSigningRequirement`` for the issue #8 hardening note.
    ///   - validator: ticket 0007's end-to-end check. `nil` refuses the
    ///     `validateEnforcement` request outright rather than answering it with
    ///     a fabricated pass — and since activation is gated on a *passing*
    ///     verdict, a daemon with no validator can start no Commitment at all,
    ///     which is the only truthful behaviour for one that cannot prove
    ///     anything (ADR 0014).
    ///   - userInterfacePresence: where announcements and lost connections are
    ///     reported. `nil` means this daemon never arms the filter for a
    ///     running user interface — the conservative direction, since an active
    ///     Commitment arms it regardless.
    ///   - filterArming: who re-runs the arming decision on request. `nil`
    ///     makes `armFilterConfiguration` a plain status read — the
    ///     conservative direction again: nothing is armed that the ordinary
    ///     conditions would not arm on their own.
    public init(
        authority: CommitmentAuthority,
        codeSigningRequirement: CodeSigningRequirement?,
        validator: (any EnforcementValidating)? = nil,
        userInterfacePresence: UserInterfacePresence? = nil,
        filterArming: (any FilterArmingReapplying)? = nil
    ) {
        self.authority = authority
        self.requirement = codeSigningRequirement
        self.validator = validator
        self.presence = userInterfacePresence
        self.filterArming = filterArming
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
        newConnection.invalidationHandler = { [weak self] in self?.connectionWentAway(key) }
        newConnection.interruptionHandler = { [weak self] in self?.connectionWentAway(key) }
        newConnection.resume()
        return true
    }

    /// Everything that follows from a connection ending: its status
    /// subscription stops, and — if it was a presentation process — Retreat is
    /// one user interface less present.
    ///
    /// This is the only place the daemon learns that a user interface has gone,
    /// and it learns it from the system rather than from the app. Quitting,
    /// force-quitting and crashing all arrive here identically (ticket 0014).
    private func connectionWentAway(_ key: ObjectIdentifier) {
        endSubscription(for: key)
        guard let presence else { return }
        Task { await presence.withdrawn(key) }
    }

    // MARK: - RetreatDaemonXPCProtocol

    public func status(reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in await authority.status() }
    }

    /// Existing clients send a bare request. Clients that negotiated command
    /// IDs wrap the request so a lost reply can be reconciled after restart.
    private static func command<Payload: Codable & Sendable>(
        _ type: Payload.Type, from data: Data
    ) throws -> (Payload, UUID?) {
        if let command = try? DaemonWireCoding.decode(CommandEnvelope<Payload>.self, from: data) {
            return (command.payload, command.commandID)
        }
        return (try decode(type, from: data), nil)
    }

    public func activate(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            let (activation, id) = try Self.command(ActivationRequest.self, from: request)
            return try await authority.activate(activation, commandID: id)
        }
    }

    public func strengthen(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            let (addition, id) = try Self.command(ScopeAddition.self, from: request)
            return try await authority.strengthen(addition, commandID: id)
        }
    }

    public func extend(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            let (change, id) = try Self.command(ExtensionRequest.self, from: request)
            return try await authority.extend(to: change.newEndTime, commandID: id)
        }
    }

    public func maintenance(request: Data, reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in
            try await authority.maintenance(Self.decode(MaintenanceRequest.self, from: request))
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

    public func validateEnforcement(reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority, validator] in
            guard let validator else {
                // No check exists on this daemon, so there is nothing truthful
                // to answer. Fabricating a pass here would be the one failure
                // ADR 0014 is written to prevent.
                throw DaemonError.internalFailure(
                    detail: "No enforcement validation is available on this daemon.")
            }
            // The verdict is filed by the validator itself, so the status
            // returned here already carries it.
            _ = await validator.validate()
            return await authority.status()
        }
    }

    public func acknowledgeExpiry(reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority] in await authority.acknowledgeExpiry() }
    }

    /// Re-runs the arming decision now, and replies with the status at this
    /// moment (``DaemonOperation/armFilterConfiguration``).
    ///
    /// Kicked off, never awaited: the first successful save blocks on macOS's
    /// filter-content consent alert, which waits on a person, and a reply
    /// deadline must not turn their deliberation into a transport failure. The
    /// caller watches `readiness.filterConfigurationIsEnabled` in later
    /// statuses for the outcome.
    public func armFilterConfiguration(reply: @escaping DaemonReply) {
        perform(reply: reply) { [authority, filterArming] in
            if let filterArming {
                Task { await filterArming.reapplyArming() }
            }
            return await authority.status()
        }
    }

    /// Records this connection as a running Retreat user interface (ADR 0014).
    ///
    /// Nothing is stored against the *client* — the connection itself is the
    /// record, and the daemon forgets it when the connection ends. A daemon
    /// with no presence tracker answers with its status and arms nothing, which
    /// is the safe direction: it can refuse a Commitment for want of a
    /// validated path, never permit one it cannot enforce.
    public func announceUserInterface(reply: @escaping DaemonReply) {
        guard let connection = NSXPCConnection.current() else {
            reply(nil, DaemonError.internalFailure(detail: "No current XPC connection.").asNSError)
            return
        }
        let key = ObjectIdentifier(connection)
        perform(reply: reply) { [authority, presence] in
            await presence?.announced(key)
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
    /// Prepare the service before asynchronous startup. Resume only after
    /// the initial enforcement state has been reconciled.
    public func makeListener(
        machServiceName: String = RetreatDaemonService.machServiceName
    ) -> NSXPCListener {
        let listener = NSXPCListener(machServiceName: machServiceName)
        listener.delegate = self
        return listener
    }

    /// Starts listening on the daemon's privileged Mach service and never
    /// returns.
    ///
    /// Used by the `RetreatDaemon` executable's `main.swift`; kept here so the
    /// launchd entry point stays a few lines and everything testable lives in
    /// the package.
    public func listenForever(
        machServiceName: String = RetreatDaemonService.machServiceName
    ) -> Never {
        let listener = makeListener(machServiceName: machServiceName)
        listener.resume()
        dispatchMain()
    }
}
