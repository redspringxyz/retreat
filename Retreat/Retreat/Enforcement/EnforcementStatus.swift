import Observation
import RetreatCore

/// What the UI knows about enforcement right now: the product-level state
/// machine of ui-spec §5, minus the transitional Expired beat that ticket 0010
/// owns.
///
/// The collection UI needs this for three reasons, and no others: to say
/// truthfully whether a Commitment is running, to warn that a deleted Website
/// stays blocked until the End Time (ADR 0005), and to keep the Start entry
/// point honest while setup is incomplete (ADR 0014).
enum EnforcementStatus: Hashable, Sendable {
    /// Onboarding unfinished or the end-to-end enforcement test not passed.
    /// A Commitment cannot be started (ticket 0011 owns the full gate).
    case setupIncomplete

    /// Filter armed and validated, no active Commitment.
    case idle

    /// One Commitment running. Its health distinguishes Active from Degraded.
    case active(Commitment)

    var activeCommitment: Commitment? {
        switch self {
        case .active(let commitment): commitment
        case .setupIncomplete, .idle: nil
        }
    }

    /// True only in Idle: a Commitment cannot be started before setup passes
    /// (ADR 0014), and while one is active every start entry point becomes a
    /// strengthen entry point instead (ADR 0006, ticket 0010).
    var canStartCommitment: Bool {
        switch self {
        case .idle: true
        case .setupIncomplete, .active: false
        }
    }

}

/// The seam between this window and the privileged daemon that actually holds
/// the Commitment (ADR 0013).
///
/// Ticket 0014 replaces the stub below with a source backed by ticket 0003's
/// XPC client, mapping `RetreatIPC.CommitmentStatus` onto ``EnforcementStatus``
/// — the extra `setupIncomplete` case is the app's, not the daemon's, because
/// onboarding readiness is not something the daemon reports. Nothing in the
/// collection UI may reach past this protocol: the daemon is the sole authority
/// on active Commitment state, and editing the collection can never touch an
/// active Scope (ADR 0005).
@MainActor
protocol EnforcementStatusSource: AnyObject, Observable {
    var status: EnforcementStatus { get }
}

/// A stand-in status source until ticket 0003 lands: it reports whatever it is
/// told to report and talks to nothing.
///
/// Deliberately settable so previews and tests can render every state in
/// ui-spec §5 without a daemon.
@MainActor
@Observable
final class StubEnforcementStatusSource: EnforcementStatusSource {
    var status: EnforcementStatus

    init(status: EnforcementStatus = .idle) {
        self.status = status
    }
}
