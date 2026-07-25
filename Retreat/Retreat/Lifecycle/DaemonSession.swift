import Foundation
import RetreatIPC

/// What it means for Retreat to be *open*, as a task that runs for the life of
/// the window (ADR 0013, 0014; ticket 0014).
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
/// crash, a restart — and a window that merely re-subscribed would come back
/// *visible but no longer announced*, which would disarm the filter underneath
/// it. Reconnecting is announcing again.
///
/// **It holds no Commitment state and forms no opinions.** Everything it can do
/// is adopt what the daemon said. When the daemon cannot be reached it adopts
/// nothing, so the window keeps showing the last thing it was actually told —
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
    /// Short, because the cost of being disconnected is a window showing stale
    /// state; long enough that a daemon which is down stays a background retry
    /// rather than a spin.
    static let reconnectionInterval: Duration = .seconds(3)

    private let authority: any CommitmentAuthorityClient
    private let adopt: @MainActor (DaemonStatus) -> Void
    private let reconnectionInterval: Duration

    /// The running loop, held so ``start()`` cannot begin a second one.
    private var running: Task<Void, Never>?

    init(
        authority: any CommitmentAuthorityClient,
        adopt: @escaping @MainActor (DaemonStatus) -> Void,
        reconnectionInterval: Duration = DaemonSession.reconnectionInterval
    ) {
        self.authority = authority
        self.adopt = adopt
        self.reconnectionInterval = reconnectionInterval
    }

    /// Starts the session, once, for the life of the *process*.
    ///
    /// Deliberately unstructured, and deliberately not a window's `.task`.
    /// Presence is what arms the filter, and ADR 0014 disarms on *quitting* an
    /// idle Retreat — not on closing its window. A session scoped to a window
    /// would take the filter down when someone pressed ⌘W with the app still
    /// running, then put it back when they reopened: a flap, and a Retreat that
    /// was briefly not what its own menu bar said it was.
    ///
    /// Idempotent, so a second window is not a second announcement.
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
            try? await Task.sleep(for: reconnectionInterval)
        }
    }

    /// Announces this user interface and validates the enforcement path.
    ///
    /// - Returns: whether the daemon answered. A `false` skips subscribing:
    ///   there is nothing on the other end to subscribe to, and the caller
    ///   waits and announces again.
    private func connect() async -> Bool {
        guard let announced = try? await authority.announceUserInterface() else { return false }
        adopt(announced)

        // Deliberately not fatal. A check that could not run leaves the
        // daemon's readiness exactly as it was — which refuses activation until
        // it passes — so the session carries on watching a daemon that is
        // there but not yet provably enforcing.
        if let validated = try? await authority.validateEnforcement() {
            adopt(validated)
        }
        return true
    }
}
