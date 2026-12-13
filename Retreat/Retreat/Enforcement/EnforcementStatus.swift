import Foundation
import Observation
import RetreatCore
import RetreatIPC

/// Local setup history affects routing only. It never authorizes activation.
struct SetupProgress {
    var hasCompletedSetup = false
    var hasInspected = false
    var approvals = PrivilegedComponentApprovals()

    /// Migration for installs that passed the test before the app recorded
    /// completion. A dated pass can establish history even after it ages out.
    static func hasPriorPass(_ daemon: DaemonStatus, asOf now: Date) -> Bool {
        guard daemon.compatibility?.isCompatibleWithClient == true,
              daemon.readiness.filterConfigurationIsEnabled,
              daemon.readiness.configurationFailure == nil,
              daemon.readiness.validation == .passed,
              let checked = daemon.readiness.validatedAt else { return false }
        return checked <= now
    }
}

/// A problem that can be addressed before starting a Commitment. An absent
/// validation result alone says nothing about any of these.
enum IdleIssue: Hashable, Sendable {
    case approvals
    case disconnected
    case incompatibleDaemon
    case filterConfiguration(FilterConfigurationFailure)
    case filterUnconfirmed

    var message: String {
        switch self {
        case .approvals: "Review Retreat’s approvals in System Settings."
        case .disconnected: "Background protection isn’t responding. Retreat is reconnecting."
        case .incompatibleDaemon: OnboardingCopy.cause(.incompatibleDaemon)
        case .filterConfiguration(.disabled): OnboardingCopy.cause(.filterNotArmed)
        case .filterConfiguration(.permissionDenied): OnboardingCopy.cause(.filterPermissionDenied)
        case .filterConfiguration(.unavailable): OnboardingCopy.cause(.filterUnavailable)
        case .filterUnconfirmed: "Retreat couldn’t confirm that network filtering is enabled."
        }
    }
}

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

    /// A returning user is waiting for the first daemon status.
    case connecting

    /// Setup was completed, but a component now needs attention.
    case needsAttention(IdleIssue)

    /// No active Commitment. Review still has to prove blocking on this path.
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
        case .setupIncomplete, .connecting, .needsAttention, .idle, .enforcementUnverified, .expired: nil
        }
    }

    /// Permits opening Choose. Confirmation requires a fresh daemon test.
    var canStartCommitment: Bool { self == .idle }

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
        case .setupIncomplete, .connecting, .needsAttention, .idle, .active, .expired:
            return nil
        }
    }

    /// True whenever Retreat cannot verify that it is enforcing what it says it
    /// is — with or without a Commitment running.
    var isDegraded: Bool { degradedPresentation != nil }

    /// Maps the daemon's whole answer onto the window's state (ADR 0013: the UI
    /// renders ``DaemonStatus``, it does not hold Commitment state).
    static func describing(
        _ daemon: DaemonStatus, asOf now: Date, setup: SetupProgress = SetupProgress()
    ) -> EnforcementStatus {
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
            return withoutCommitment(daemon, asOf: now, setup: setup)
        }
    }

    /// Shared by ordinary idle and an acknowledged expiry. A failed path
    /// test belongs to the flow that requested it. Only actual enforcement
    /// health can put the window into the Degraded treatment.
    static func withoutCommitment(
        _ daemon: DaemonStatus, asOf now: Date, setup: SetupProgress = SetupProgress()
    ) -> EnforcementStatus {
        if let reason = daemon.enforcement.degradedReason {
            return .enforcementUnverified(reason)
        }
        guard setup.hasCompletedSetup || SetupProgress.hasPriorPass(daemon, asOf: now) else {
            return .setupIncomplete
        }
        if setup.hasInspected && !setup.approvals.allAreApproved {
            return .needsAttention(.approvals)
        }
        guard daemon.compatibility?.isCompatibleWithClient == true else {
            return .needsAttention(.incompatibleDaemon)
        }
        if let failure = daemon.readiness.configurationFailure {
            return .needsAttention(.filterConfiguration(failure))
        }
        if daemon.readiness.validation == .failed(.extensionNotApproved) {
            return .needsAttention(.approvals)
        }
        // The first status can precede the daemon rearming the filter.
        // A false preference alone is not evidence of a refusal.
        if daemon.readiness.validation == .failed(.filterNotArmed) {
            return .needsAttention(.filterUnconfirmed)
        }
        return .idle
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
    var setupProgress: SetupProgress { get set }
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
    var setupProgress = SetupProgress()

    init(status: EnforcementStatus = .idle) {
        self.status = status
    }
}
