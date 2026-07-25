import Foundation
import RetreatIPC

/// What it means for Retreat to be *open*, as a task that runs for the life of
/// the process (ADR 0013, 0014; ticket 0014).
///
/// It does three things in order, and repeats them for as long as it is alive:
///
/// 1. **Announces this process** to the daemon, which is what arms the filter
///    while a Retreat user interface is running (story 53). The announcement
///    lasts as long as the connection, so nothing here has to — or can —
///    withdraw it. Quitting, force-quitting and crashing all reach the daemon
///    the same way: the connection ends.
/// 2. **Validates the enforcement path**, because ADR 0014's sentence is
///    "opening Retreat arms *and* validates the filter". A Mac whose path has
///    not been proven refuses to start a Commitment, and the honest moment to
///    find that out is on opening rather than under time pressure at the
///    activation control.
/// 3. **Subscribes** to the daemon's status pushes, and adopts every one.
///
/// The loop exists because the daemon can go away and come back — an update, a
/// crash, a restart — and a surface that merely re-subscribed would come back
/// *visible but no longer announced*, which would disarm the filter underneath
/// it. Reconnecting is announcing again.
///
/// **The lifetime is the process, not a window.** ADR 0014 disarms when an idle
/// Retreat *quits*, not when its window closes, so this is started once at
/// start-up and owned by nothing on screen. A session a window owned would take
/// the filter down on ⌘W with the app still running and put it back on
/// reopening — a flap, and a Retreat briefly disagreeing with its own menu bar
/// — and a second window would have been a second announcement.
///
/// **It holds no Commitment state and forms no opinions.** Everything it can do
/// is adopt what the daemon said. When the daemon cannot be reached it adopts
/// nothing, so surfaces keep showing the last thing they were actually told —
/// and, at launch, that is nothing at all, which renders as setup-incomplete
/// rather than as any claim about enforcement (ui-spec §2).
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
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
    private let now: @Sendable () -> Date

    /// The running loop, held so ``start()`` cannot begin a second one.
    private var running: Task<Void, Never>?

    init(
        authority: any CommitmentAuthorityClient,
        adopt: @escaping @MainActor (DaemonStatus) -> Void,
        reconnectionInterval: Duration = DaemonSession.reconnectionDelay,
        now: @escaping @Sendable () -> Date = { .now }
    ) {
        self.authority = authority
        self.adopt = adopt
        self.reconnection = reconnectionInterval
        self.now = now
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
        running?.cancel()
        running = nil
    }

    /// Runs until cancelled.
    func run() async {
        while !Task.isCancelled {
            if await connect() {
                // Returns when the stream finishes, which the client does when
                // the connection is lost rather than going quietly silent.
                for await pushed in authority.statusChanges() {
                    adopt(pushed)
                }
            }
            try? await Task.sleep(for: reconnection)
        }
    }

    /// Announces this user interface and, unless the daemon already has a
    /// current word on the enforcement path, validates it.
    ///
    /// - Returns: whether the daemon answered. A `false` skips subscribing:
    ///   there is nothing on the other end to subscribe to, and the caller
    ///   waits and announces again.
    private func connect() async -> Bool {
        guard let announced = try? await authority.announceUserInterface() else { return false }
        adopt(announced)

        guard shouldValidate(given: announced) else { return true }

        // Deliberately not fatal. A check that could not run leaves the
        // daemon's readiness exactly as it was — which refuses activation until
        // it passes — so the session carries on watching a daemon that is there
        // but not yet provably enforcing.
        if let validated = try? await authority.validateEnforcement() {
            adopt(validated)
        }
        return true
    }

    /// Whether opening warrants a fresh end-to-end check.
    ///
    /// A verdict the daemon established moments ago describes the same network
    /// path this connection is on, so it is reused rather than re-established.
    /// Without this, a daemon that flaps would be re-probed on every
    /// reconnection — real connections to the controlled test domain every few
    /// seconds, for as long as the flapping lasted.
    ///
    /// The window is ``EnforcementReadinessReport/maximumValidationAge``, the
    /// same one the activation flow and the daemon's own activation gate use, so
    /// reusing a verdict here can never leave a Commitment resting on evidence
    /// either of them would call stale.
    private func shouldValidate(given status: DaemonStatus) -> Bool {
        !status.readiness.isFresh(asOf: now())
    }
}
