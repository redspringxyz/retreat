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
    /// It could not be reached, and the two explanations the app can check for
    /// itself are both ruled out: macOS reports the background item approved,
    /// and the program this bundle's launchd job names is on disk here
    /// (``BackgroundItemStartupEvidence``, issue #79). Kept apart from
    /// ``daemonUnavailable`` because only this one has something to tell a
    /// person to do.
    case daemonApprovedButNotRunning
    /// The daemon took the request and did not answer it within the call's
    /// bounded wait (issue #76). Kept apart from ``daemonUnavailable`` for the
    /// same reason ``connectionNotAuthorized`` is: something was there, and
    /// saying "couldn't reach it" about a component that accepted the request
    /// would be a guess dressed as a diagnosis.
    case daemonDidNotAnswer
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

/// A refused activation, shown inline on the review screen (ux-overhaul
/// wireframes; ADR 0014, story 26).
///
/// Refused, not "offered with a warning": this value carries one plain
/// sentence saying nothing started, the named cause behind a disclosure, and
/// a Try Again. It has no field that could render a proceed-anyway control,
/// because no such control exists.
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
        case .daemonDidNotAnswer:
            self.init(cause: .daemonDidNotAnswer)
        case .notAuthorized:
            self.init(cause: .connectionNotAuthorized)
        case .enforcementNotValidated(let refusal):
            self.init(cause: ActivationRefusalCause(validationRefusal: refusal))
        case .noActiveCommitment, .strengtheningAddsNoWebsites, .extensionDoesNotStrengthen,
            .extensionExceedsActivationBoundary, .malformedRequest, .internalFailure:
            self.init(cause: .unspecified)
        }
    }

    /// The one plain sentence the review screen shows in place of its
    /// readiness line. Nothing started, and it says so.
    var headline: String {
        switch cause {
        case .scopeResolvedEmpty:
            "What you chose doesn’t contain any websites right now, so nothing started."
        default:
            "Retreat couldn’t verify blocking, so nothing started."
        }
    }

    /// The named cause, behind the details disclosure. Always says something —
    /// when Retreat cannot attribute the cause it admits that rather than
    /// inventing one.
    var causeDetail: String {
        switch cause {
        case .privilegedComponentsNotApproved:
            "Retreat isn’t approved in System Settings yet."
        case .filterNotResponding:
            "The part of Retreat that blocks websites didn’t respond. It may be restarting "
                + "after a macOS update."
        case .enforcementUnproven:
            "Retreat couldn’t confirm that blocking works on this network right now."
        case .daemonUnavailable:
            "Retreat couldn’t reach its background protection — the part that keeps a "
                + "Commitment running."
        case .daemonApprovedButNotRunning:
            // Says the two things it has established, what Retreat already
            // tried on its own (issue #93's automatic re-bootstrap), and then
            // hedges the one thing it has not: the app cannot read macOS's
            // record of the registration, so "needs a fresh start" is offered
            // as the usual reason, never as a finding.
            "macOS reports Retreat’s background protection as approved, and Retreat’s own copy "
                + "of it is in place — and nothing answered, even after Retreat tried "
                + "re-registering it. Usually that means macOS’s record of it needs a fresh "
                + "start: switching Retreat off and on under Login Items & Extensions is the "
                + "lightest way to give it one, and installing Retreat again is the surest."
        case .daemonDidNotAnswer:
            "Background protection took the request and didn’t answer, so nothing has started."
        case .connectionNotAuthorized:
            "Retreat couldn’t confirm it was talking to its own genuine components, so it "
                + "didn’t hand over the Commitment."
        case .scopeResolvedEmpty:
            "Remove and re-make the choice, or add websites to the groups you chose."
        case .unspecified:
            "Retreat can’t name the cause this time. Try again, and if it keeps happening, "
                + "check that Retreat is still allowed in System Settings."
        }
    }

    /// The only action offered. There is no second, weaker one.
    var retryTitle: String { ActivationCopy.tryAgainTitle }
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
        .daemonApprovedButNotRunning,
        .daemonDidNotAnswer,
        .connectionNotAuthorized,
        .scopeResolvedEmpty,
        .unspecified,
    ]
}
#endif
