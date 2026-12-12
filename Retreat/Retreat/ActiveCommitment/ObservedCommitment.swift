import Foundation
import RetreatCore
import RetreatIPC

/// The active Commitment as a presentation surface holds it: the daemon's last
/// report, plus the instant that report was taken.
///
/// Both halves are needed. The daemon pushes status on a roughly one-minute
/// cadence (ticket 0004), and a countdown that only moved when a push arrived
/// would sit visibly still for most of a minute. So surfaces re-project *from*
/// the last push using their own ticker — and to do that honestly they need to
/// know when the push was taken.
///
/// Nothing here can invent duration. Elapsed time is clamped at zero, so a
/// backwards clock cannot make the remaining duration grow, and the decay is
/// arithmetic on a number the daemon supplied rather than a second opinion about
/// how much time is left. The daemon remains the authority; this is its answer,
/// rendered forward.
struct ObservedCommitment: Hashable, Sendable {
    /// What the daemon reported.
    let status: ActiveCommitmentStatus

    /// When it reported it — ``DaemonStatus/observedAt``.
    let observedAt: Date

    /// The daemon's enforcement verdict alongside this report, which is where
    /// *why* lives: ``ActiveCommitmentStatus/health`` says only healthy or
    /// Degraded, and the three Degraded causes read differently enough to a
    /// person that flattening them here would lose the difference for every
    /// surface downstream (ADR 0018, ticket 0011).
    ///
    /// Optional because a surface may build one of these by hand; the daemon
    /// path always supplies the verdict, and a missing one produces honest
    /// general copy rather than an invented cause.
    let enforcement: EnforcementHealthStatus?

    init(
        status: ActiveCommitmentStatus,
        observedAt: Date,
        enforcement: EnforcementHealthStatus? = nil
    ) {
        self.status = status
        self.observedAt = observedAt
        self.enforcement = enforcement
    }

    /// The original activation instant. Extensions never move it (ADR 0004).
    var activatedAt: Date { status.activatedAt }

    /// Whether Retreat can currently verify that the full Scope is enforced.
    var health: CommitmentHealth {
        enforcement?.health == .degraded ? .degraded : status.health
    }

    /// Why enforcement is unverified, or `nil` when it is verified.
    var degradedReason: DegradedReason? {
        guard health == .degraded else { return nil }
        return enforcement?.degradedReason
    }

    /// The Scope, as the domain type, so callers can ask hierarchical questions
    /// of it rather than comparing domain names themselves.
    var scope: Scope {
        Scope(generation: status.scopeGeneration, domains: status.scope)
    }

    /// The Scope in a stable order, for the inspectable list (ui-spec §9).
    var orderedDomains: [Domain] {
        status.scope.sorted { $0.name < $1.name }
    }

    /// The fixed 24-hour boundary, anchored to the original activation.
    var boundary: ActivationBoundary {
        // Use the authority's projected cap. Powered-off time and wall-clock
        // changes shift the projection without changing the elapsed budget.
        ActivationBoundary(activatedAt: latestPermittedEndTime.addingTimeInterval(
            -CommitmentDuration.maximumSeconds))
    }

    /// The latest End Time any extension may reach.
    var latestPermittedEndTime: Date { status.latestPermittedEndTime }

    /// Running time left as of `now`, decayed locally from the last push.
    ///
    /// **This is the firm number** — the End Time is only its calendar
    /// rendering (ADR 0015).
    func remainingDuration(asOf now: Date) -> TimeInterval {
        if let bootID = status.bootID, bootID == BootClock.bootID,
            let deadline = status.expiryContinuousSeconds
        {
            return max(0, min(status.remainingDuration, deadline - BootClock.continuousSeconds))
        }
        let elapsed = max(0, now.timeIntervalSince(observedAt))
        return max(0, status.remainingDuration - elapsed)
    }

    /// The End Time as projected right now. A projection, never a promise:
    /// powered-off time does not consume the remaining duration, so it can move
    /// later (ADR 0015).
    func projectedEndTime(asOf now: Date) -> ProjectedEndTime {
        ProjectedEndTime(
            projectingFrom: now,
            remainingDuration: remainingDuration(asOf: now)
        )
    }

    /// How many more seconds of End Time an extension could still add. Zero
    /// means the End Time already sits at the boundary, and the surface says
    /// *why* rather than hiding the control (ui-spec §9).
    func maximumExtension(asOf now: Date) -> TimeInterval {
        boundary.maximumExtension(beyond: projectedEndTime(asOf: now))
    }

    /// Whether the End Time reads *later* than it did in `previous`, without
    /// any extension having happened — the shape a shutdown leaves behind
    /// (ADR 0015, story 46).
    ///
    /// **Known limit.** This compares two reports, so it can only speak when
    /// something was here to see both. Sleep, a set clock and a time-zone change
    /// all happen with the app running and are caught. A full power-off restarts
    /// the app too, and the first report it receives afterwards has nothing to be
    /// compared against — the case story 46 names most directly is the one case
    /// this cannot detect on its own. Closing it means the daemon saying it
    /// re-projected, which is a ``DaemonStatus`` change rather than a UI one.
    ///
    /// An extension moves the End Time later too, but it does so by adding
    /// remaining duration; powered-off time moves the projection while the
    /// remaining duration stays put or falls. Requiring the remaining duration
    /// not to have grown is what tells the two apart, so an extension never
    /// produces an explanation about a Mac that was never shut down.
    ///
    /// The tolerance absorbs ordinary jitter between pushes: two reports a
    /// minute apart during normal running describe the same End Time to within
    /// the time it took to compose them.
    func projectionMovedLater(
        than previous: ObservedCommitment,
        tolerance: TimeInterval = 120
    ) -> Bool {
        guard status.remainingDuration <= previous.status.remainingDuration else { return false }
        let previousEndTime = previous.status.projectedEndTime.date
        let currentEndTime = status.projectedEndTime.date
        return currentEndTime.timeIntervalSince(previousEndTime) > tolerance
    }
}
