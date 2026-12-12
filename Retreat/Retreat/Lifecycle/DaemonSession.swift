import Foundation
import RetreatIPC

/// Owns presence and the status stream. Setup and Review own requests
/// for proof. Starting either must never delay attaching the subscription.
@MainActor
final class DaemonSession {
    /// How long to wait before reconnecting to a daemon that is not answering.
    ///
    /// Short, because the cost of being disconnected is a surface showing stale
    /// state; long enough that a daemon which is down stays a background retry
    /// rather than a spin.
    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated static let reconnectionDelay: Duration = .seconds(3)

    private let authority: any CommitmentAuthorityClient
    private let adopt: @MainActor (DaemonStatus) -> Void
    private let reconnection: Duration
    private let disconnected: @MainActor () -> Void

    /// The running loop, held so ``start()`` cannot begin a second one.
    private var running: Task<Void, Never>?
    private var announcing: Task<DaemonStatus, Error>?
    private var backoff: Task<Void, Never>?


    init(
        authority: any CommitmentAuthorityClient,
        adopt: @escaping @MainActor (DaemonStatus) -> Void,
        reconnectionInterval: Duration = DaemonSession.reconnectionDelay,
        disconnected: @escaping @MainActor () -> Void = {}
    ) {
        self.authority = authority
        self.adopt = adopt
        self.reconnection = reconnectionInterval
        self.disconnected = disconnected
    }

    /// Starts the session, once, for the life of the process.
    ///
    /// Idempotent and deliberately unstructured: see the note on the type about
    /// why this is not a window's `.task`.
    func start() {
        guard running == nil else { return }
        running = Task { [weak self] in await self?.run() }
    }

    /// Ends the session. Only tests need this — the shipping app's session ends
    /// when the process does, which is the same thing the daemon sees.
    func stop() {
        backoff?.cancel()
        running?.cancel()
        running = nil
    }

    /// Registration may finish during reconnect backoff. A first consent
    /// request needs an announced connection before it can ask for arming.
    /// The daemon deduplicates presence by connection identity.
    func announce() async throws -> DaemonStatus {
        if let announcing { return try await announcing.value }
        let attempt = Task { try await authority.announceUserInterface() }
        announcing = attempt
        defer { announcing = nil }
        let status = try await attempt.value
        backoff?.cancel()
        return status
    }

    /// Runs until cancelled.
    func run() async {
        var delay = reconnection
        while !Task.isCancelled {
            if let status = try? await announce() {
                guard !Task.isCancelled else { return }
                adopt(status)
                delay = reconnection
                for await pushed in authority.statusChanges() {
                    guard !Task.isCancelled else { return }
                    adopt(pushed)
                }
            }
            guard !Task.isCancelled else { return }
            disconnected()
            let pause = Task<Void, Never> { [delay] in try? await Task.sleep(for: delay) }
            backoff = pause
            await withTaskCancellationHandler {
                await pause.value
            } onCancel: { pause.cancel() }
            backoff = nil
            delay = min(delay * 2, .seconds(15))
        }
    }
}
