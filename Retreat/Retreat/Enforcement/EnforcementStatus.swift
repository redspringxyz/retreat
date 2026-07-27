import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// What the UI knows about enforcement right now: the product-level state
/// machine of ui-spec §5.
///
/// One value, read by every surface in the window, so the status card, the
/// collection ribbon and the Start entry point can never disagree about what is
/// running (ui-spec §2 principle 6).
enum EnforcementStatus: Hashable, Sendable {
    /// Onboarding unfinished or the end-to-end enforcement test not passed.
    /// A Commitment cannot be started (ticket 0012 owns the full gate).
    case setupIncomplete

    /// Filter armed and validated, no active Commitment.
    case idle

    /// No Commitment is running **and** Retreat cannot verify enforcement.
    ///
    /// The fail-open case (ADR 0018, stories 69–70): no valid Scope could be
    /// recovered, so Retreat has stopped blocking and says so. It is emphatically
    /// not a healthy idle Mac, which is why it is its own case rather than being
    /// folded into ``idle``. Ticket 0011 owns its full Degraded treatment and its
    /// single notification; what matters here is that the mapping cannot quietly
    /// launder it into "Ready".
    case enforcementUnverified(DegradedReason)

    /// One Commitment running. Its health distinguishes Active from Degraded.
    case active(ObservedCommitment)

    /// The Commitment has ended. A brief, stateless acknowledgment, then back to
    /// Idle — no statistics of any kind (ADR 0011, App Map decision #7).
    case expired(endedAt: Date)

    var activeCommitment: ObservedCommitment? {
        switch self {
        case .active(let commitment): commitment
        case .setupIncomplete, .idle, .enforcementUnverified, .expired: nil
        }
    }

    /// True only in Idle: an armed, validated Mac with no Commitment on it.
    ///
    /// Not before setup passes (ADR 0014); not while enforcement is unverified,
    /// because Retreat would be offering protection it has evidence it is not
    /// providing; not while one is active, because every start entry point
    /// becomes a strengthen entry point instead (ADR 0006); and not during the
    /// end-of-Commitment beat, which lasts seconds and then resolves into
    /// whichever of the above is true.
    var canStartCommitment: Bool {
        switch self {
        case .idle: true
        case .setupIncomplete, .enforcementUnverified, .active, .expired: false
        }
    }

    /// The Degraded treatment this status calls for, or `nil` when Retreat can
    /// verify what it is doing (ui-spec §11, ADR 0018).
    ///
    /// Derived here rather than in each surface, so the status card, the
    /// collection ribbon and (ticket 0013) the menu bar cannot end up describing
    /// the same failure three different ways.
    var degradedPresentation: DegradedPresentation? {
        switch self {
        case .enforcementUnverified(let reason):
            return .describing(reason, subject: .noCommitment)
        case .active(let commitment) where commitment.health == .degraded:
            return .describing(commitment.degradedReason, subject: .commitment)
        case .setupIncomplete, .idle, .active, .expired:
            return nil
        }
    }

    /// True whenever Retreat cannot verify that it is enforcing what it says it
    /// is — with or without a Commitment running.
    var isDegraded: Bool { degradedPresentation != nil }

    /// Maps the daemon's whole answer onto the window's state (ADR 0013: the UI
    /// renders ``DaemonStatus``, it does not hold Commitment state).
    ///
    /// The idle case is the one that needs care. An idle Commitment paired with
    /// Degraded enforcement is the fail-open case, and reporting it as "Ready"
    /// would be Retreat claiming protection it has verified is absent — so
    /// enforcement health is read *before* readiness, and only a healthy daemon
    /// whose last end-to-end check passed reaches ``idle``.
    static func describing(_ daemon: DaemonStatus, asOf now: Date) -> EnforcementStatus {
        switch daemon.commitment {
        case .active(let active):
            return .active(
                ObservedCommitment(
                    status: active,
                    observedAt: daemon.observedAt,
                    enforcement: daemon.enforcement
                )
            )
        case .expired(let endedAt):
            return .expired(endedAt: endedAt)
        case .idle:
            return withoutCommitment(daemon, asOf: now)
        }
    }

    /// What the window shows when no Commitment is running — either because
    /// none has started, or because the one that was has ended and been
    /// acknowledged.
    ///
    /// Enforcement health is read before readiness so the fail-open case cannot
    /// be reported as "Ready". Readiness is then read by *why* activation would
    /// be refused, not by whether it would be — because two of the refusals are
    /// not setup problems (issue #95):
    ///
    /// - **Never validated** is the setup gate's one true condition: this Mac
    ///   has never proven it can block anything (ADR 0014).
    /// - **Stale but passed** is a set-up Mac whose evidence is merely old.
    ///   Mapping it to `setupIncomplete` put every set-up Mac back behind the
    ///   full "Finish setting up Retreat" gate two minutes after each passing
    ///   test, forever (issue #95). Idle is safe here because freshness is
    ///   enforced where irreversibility lives: every activation attempt runs
    ///   ``DaemonEnforcementReadinessChecker/checkReadiness()``, which has the
    ///   daemon *re-run* the end-to-end check, and beat 4 refuses to confirm on
    ///   anything older than `ReadinessResult.maximumAge`. The idle window must
    ///   not impersonate the setup gate to re-enforce a rule activation already
    ///   enforces.
    /// - **Failed** is neither. The person finished setup, so the gate would
    ///   lie; and Ready would claim protection the last check disproved. It is
    ///   the honesty state, ``enforcementUnverified``.
    static func withoutCommitment(_ daemon: DaemonStatus, asOf now: Date) -> EnforcementStatus {
        if let reason = daemon.enforcement.degradedReason {
            return .enforcementUnverified(reason)
        }
        switch daemon.readiness.activationRefusal(asOf: now) {
        case .none:
            return .idle
        case .neverValidated:
            return .setupIncomplete
        case .validationStale:
            return .idle
        case .validationFailed(let failure):
            // Reachable with healthy enforcement: the XPC `validateEnforcement`
            // call files its verdict in the readiness report but reports no
            // fault to the health coordinator, and the coordinator only runs
            // the check itself during a Commitment (path changes) or once
            // already Degraded (recovery). So an idle-time check that failed —
            // the onboarding test run with the network down, say — leaves
            // `enforcement` healthy and lands here.
            return .enforcementUnverified(unverifiedReason(for: failure))
        }
    }

    /// ADR 0018's reason for a failed idle-time validation.
    ///
    /// Mirrors `EnforcementValidator.degradedReason(for:)`, which lives in
    /// RetreatAuthority — the daemon's module, which the app deliberately does
    /// not link (ADR 0013). The split is the same one: the first two failures
    /// mean nothing is on the path at all, which is fail-open; the rest mean
    /// the check could not establish enforcement through the current path.
    static func unverifiedReason(for failure: EnforcementValidationFailure) -> DegradedReason {
        switch failure {
        case .extensionNotApproved, .filterNotArmed: .failedOpen
        case .connectionNotDropped, .networkUnavailable, .inconclusive: .pathUnverified
        }
    }
}

/// The seam between this window and the privileged daemon that actually holds
/// the Commitment (ADR 0013).
///
/// Nothing in the window may reach past this protocol: the daemon is the sole
/// authority on active Commitment state, and editing the collection can never
/// touch an active Scope (ADR 0005). ``ActiveCommitmentModel`` is the conforming
/// type in the shipping app — it is the one subscriber to the daemon's status
/// stream, so there is exactly one place the window's truth comes from.
@MainActor
protocol EnforcementStatusSource: AnyObject, Observable {
    var status: EnforcementStatus { get }
}

/// A stand-in status source: it reports whatever it is told to report and talks
/// to nothing.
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
