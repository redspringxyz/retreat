import Foundation
import RetreatCore
import RetreatIPC

/// Why Retreat would not start a Commitment.
///
/// Every case is something Retreat can say out loud. There is deliberately no
/// case that means "we are not sure, but you can go ahead anyway" — a cause
/// Retreat cannot name still refuses (``unspecified``).
///
/// `nonisolated` (here and on the extensions, which do not inherit it) so the
/// nonisolated ``DaemonEnforcementReadinessChecker`` can build one; nothing
/// here needs an actor.
nonisolated enum ActivationRefusalCause: Hashable, Sendable {
    /// The privileged components are not approved in System Settings yet.
    case privilegedComponentsNotApproved
    /// The filter did not answer the readiness probe.
    case filterNotResponding
    /// The end-to-end enforcement check did not establish that the real
    /// network path is being enforced.
    case enforcementUnproven
    /// The daemon could not be reached at all.
    case daemonUnavailable
    /// The daemon was reached, but the connection's code-signing requirement
    /// could not be established, so neither end would talk over it. Reached and
    /// refused is not the same as unreachable, and the copy must not conflate
    /// them.
    case connectionNotAuthorized
    /// What the user chose resolves to no Websites.
    case scopeResolvedEmpty
    /// Something went wrong that Retreat cannot attribute.
    case unspecified
}

nonisolated extension ActivationRefusalCause {
    /// Maps ticket 0007's validation refusal onto the cause the user is shown.
    ///
    /// The two failures that mean a privileged component is missing or switched
    /// off get their own copy, because "approve Retreat in System Settings" is
    /// something the person can act on and "the check didn't pass" is not.
    /// Everything else — including a check that has aged out — is honestly
    /// ``enforcementUnproven``: Retreat has not established that this path is
    /// enforced, whatever the reason, and the flow's answer is the same
    /// (ui-spec §6 step 3, §8).
    init(validationRefusal: ActivationValidationRefusal) {
        switch validationRefusal.failure {
        case .extensionNotApproved:
            self = .privilegedComponentsNotApproved
        case .filterNotArmed:
            self = .filterNotResponding
        case .connectionNotDropped, .networkUnavailable, .inconclusive, .none:
            self = .enforcementUnproven
        }
    }
}

/// The terminal state of a refused activation (Hard States wireframe C1,
/// ADR 0014, story 26).
///
/// Refused, not "offered with a warning": this value carries a title, a body
/// that says nothing started, the named cause, and a Retry. It has no field
/// that could render a proceed-anyway control, because no such control exists.
///
/// `nonisolated` so the nonisolated ``DaemonEnforcementReadinessChecker`` can
/// build one; nothing here needs an actor.
nonisolated struct ActivationRefusal: Hashable, Sendable {
    let cause: ActivationRefusalCause

    init(cause: ActivationRefusalCause) {
        self.cause = cause
    }

    /// Maps a daemon refusal into this state. Returns `nil` for
    /// ``DaemonError/commitmentAlreadyActive``, which is a routing signal into
    /// strengthening rather than a refusal (story 30).
    init?(daemonError: DaemonError) {
        switch daemonError {
        case .commitmentAlreadyActive:
            return nil
        case .scopeResolvedEmpty:
            self.init(cause: .scopeResolvedEmpty)
        case .daemonUnavailable:
            self.init(cause: .daemonUnavailable)
        case .notAuthorized:
            self.init(cause: .connectionNotAuthorized)
        case .enforcementNotValidated(let refusal):
            self.init(cause: ActivationRefusalCause(validationRefusal: refusal))
        case .noActiveCommitment, .strengtheningAddsNoWebsites, .extensionDoesNotStrengthen,
            .extensionExceedsActivationBoundary, .malformedRequest, .internalFailure:
            self.init(cause: .unspecified)
        }
    }

    var title: String { "Can’t start right now." }

    var body: String {
        "Retreat checks enforcement before every Commitment. This check didn’t pass, so "
            + "nothing has started — your Websites are still available."
    }

    var causeHeading: String { "What didn’t pass" }

    /// Always says something. When Retreat cannot attribute the cause it
    /// admits that rather than inventing one (ui-spec §2).
    var causeDetail: String {
        switch cause {
        case .privilegedComponentsNotApproved:
            "Retreat’s privileged components aren’t approved in System Settings yet."
        case .filterNotResponding:
            "The privileged filter didn’t respond to the readiness probe. It may be restarting "
                + "after a macOS update."
        case .enforcementUnproven:
            "Retreat couldn’t confirm that the real network path is being enforced end to end."
        case .daemonUnavailable:
            "Retreat couldn’t reach the privileged component that holds Commitments."
        case .connectionNotAuthorized:
            "Retreat reached its privileged component but couldn’t establish that it was the "
                + "genuine one, so it didn’t hand over the Commitment."
        case .scopeResolvedEmpty:
            "What you chose doesn’t contain any Websites right now."
        case .unspecified:
            "Retreat can’t name the cause this time. Retry, and if it keeps happening, check "
                + "that Retreat’s privileged components are still approved in System Settings."
        }
    }

    /// The only action offered. There is no second, weaker one.
    var retryTitle: String { "Retry" }
}

#if DEBUG
nonisolated extension ActivationRefusalCause {
    /// Every case, for sweeps over the copy. Kept beside the type so a new
    /// case cannot quietly escape the copy tests.
    static let allSampleCauses: [ActivationRefusalCause] = [
        .privilegedComponentsNotApproved,
        .filterNotResponding,
        .enforcementUnproven,
        .daemonUnavailable,
        .connectionNotAuthorized,
        .scopeResolvedEmpty,
        .unspecified,
    ]
}
#endif
