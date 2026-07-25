import Foundation

/// Where user-interface presence is reported: ``FilterArmingCoordinator`` in
/// the daemon, a recorder in tests.
///
/// A protocol so the presence rules — counting, the grace period — can be
/// tested without a filter configuration, which needs an approved system
/// extension and a human at System Settings. It carries ADR 0014's second
/// arming condition and nothing else; see ``FilterArmingPolicy`` for why `false`
/// arriving here can never weaken a Commitment (stories 53–56).
public protocol UserInterfacePresenceReporting: Sendable {
    func setUserInterfaceIsRunning(_ isRunning: Bool) async
}

/// How the daemon knows a Retreat presentation process is running — the half of
/// ADR 0014 that ``FilterArmingCoordinator`` deliberately left to this ticket.
///
/// **The signal is the lifetime of an XPC connection, not a report.** A
/// presentation process says *once* that it is a user interface, on a
/// connection it then keeps open for as long as it lives. There is no way to
/// say the opposite: absence is the connection ending, which the kernel
/// observes rather than the app cooperating in. That is what makes force-quit,
/// a crash, and a plain quit the same event here — an app that dies cannot
/// forget to file its own departure, and one that is compromised cannot claim
/// to have left in order to get the filter disarmed.
///
/// Two consequences worth stating, because they are the reason for the shape:
///
/// - **Announcing is opt-in.** A connection that never announces — the
///   development loop's `dev-daemon.sh status`, or any future diagnostic — is
///   not a presentation process and does not arm anything. Connection lifetime
///   alone would have made every reader of `status()` arm the filter.
/// - **Presence is counted, not owned.** ADR 0014 says "while the Retreat UI is
///   running" and Retreat ships two presentation processes (main window and
///   menu bar, ticket 0013). Either one counts: presence rises with the first
///   announcement and falls only after the last connection has gone. Ticket
///   0013's menu bar announces through the very same call and needs no new
///   rule.
///
/// None of this can weaken a Commitment. Presence is one of three independent
/// reasons to arm (``FilterArmingPolicy``), so losing every presentation
/// process while a Commitment is active changes nothing at all.
public actor UserInterfacePresence {
    /// How long the daemon waits, after the last presentation process goes,
    /// before it reports that no user interface is running.
    ///
    /// The falling edge is delayed and the rising edge is not, because the two
    /// mistakes are not symmetrical: arming a moment early costs filter-path
    /// overhead on an idle Mac, and disarming a moment early would take the
    /// filter down between an app quitting and the same app relaunching. Five
    /// seconds comfortably covers a relaunch, a crash-and-reopen, and the menu
    /// bar handing over to the main window, and it is short enough that an
    /// idle Mac is back to zero filter callbacks (issue #15's disarmed
    /// requirement) almost immediately.
    public static let departureGrace: Duration = .seconds(5)

    private let reporting: any UserInterfacePresenceReporting
    private let grace: Duration

    /// The connections that have announced themselves and not yet gone.
    private var announcedConnections: Set<ObjectIdentifier> = []

    /// The pending falling edge, cancelled by any announcement that arrives
    /// first.
    private var settling: Task<Void, Never>?

    /// What was last reported. Not "is a connection open" — during the grace
    /// period there is none, and this is still `true`, which is the point.
    ///
    /// Internal, not public: production has no reader, because the answer's only
    /// consumer is the arming coordinator and it is *told* rather than asking.
    /// Tests read it through `@testable`.
    private(set) var isRunning = false

    public init(
        reporting: any UserInterfacePresenceReporting,
        grace: Duration = UserInterfacePresence.departureGrace
    ) {
        self.reporting = reporting
        self.grace = grace
    }

    /// A presentation process announced itself on `connection`.
    ///
    /// Idempotent per connection, and immediate: a Retreat that has just opened
    /// should find the filter armed by the time someone reaches the activation
    /// control (story 53), not a grace period later.
    public func announced(_ connection: ObjectIdentifier) async {
        settling?.cancel()
        settling = nil
        announcedConnections.insert(connection)
        guard !isRunning else { return }
        isRunning = true
        await reporting.setUserInterfaceIsRunning(true)
    }

    /// `connection` has gone — invalidated, interrupted, or its process died.
    ///
    /// A no-op for a connection that never announced anything, so an ordinary
    /// `status()` caller disconnecting cannot take the filter down.
    public func withdrawn(_ connection: ObjectIdentifier) {
        guard announcedConnections.remove(connection) != nil else { return }
        guard announcedConnections.isEmpty else { return }
        settling?.cancel()
        settling = Task { [grace] in
            try? await Task.sleep(for: grace)
            guard !Task.isCancelled else { return }
            await self.settleDeparture()
        }
    }

    /// The falling edge, once the grace period has passed without anything
    /// announcing itself.
    private func settleDeparture() async {
        guard announcedConnections.isEmpty, isRunning else { return }
        settling = nil
        isRunning = false
        await reporting.setUserInterfaceIsRunning(false)
    }
}

extension FilterArmingCoordinator: UserInterfacePresenceReporting {}
