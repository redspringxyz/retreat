import Foundation

/// The complete set of operations the privileged daemon exposes.
///
/// This enum is the single source of truth for the daemon's wire surface, and
/// it exists so the surface can be *enumerated* in a test: ADR 0004's one-way
/// rule is only credible if there is provably no operation — not even a
/// disabled or debug one — that could weaken an active Commitment.
///
/// Every case below either **inspects** a Commitment or makes it **stricter**.
/// There is deliberately no stop, cancel, pause, shorten, shrink, remove,
/// exception, override, or emergency-release operation, and none may ever be
/// added: weakening a Commitment is not a capability Retreat's privileged
/// authority has, so no UI, script, or future caller can request it.
public enum DaemonOperation: String, CaseIterable, Hashable, Sendable {
    /// Read the current authority state. Inspection only.
    case status

    /// Temporarily exclude new activation during an idle-only update or removal.
    case maintenance

    /// Start the one permitted active Commitment (ADR 0006). Refused with
    /// ``DaemonError/commitmentAlreadyActive`` while one is active — the app
    /// routes that into strengthening (story 30).
    case activate

    /// Add Websites, or Groups resolved at this moment, to the active Scope.
    /// Strictly additive: produces a new Scope generation that is a strict
    /// superset of the previous one (ADR 0004, 0005; stories 35–37).
    case strengthen

    /// Move the End Time later, within the original 24-hour activation
    /// boundary (ADR 0004; stories 38–40). Earlier End Times are refused.
    case extend

    /// Subscribe to authority state changes so presentation surfaces stay
    /// truthful without polling. Inspection only.
    case subscribeToStatusChanges

    /// Run the end-to-end enforcement validation and report the resulting
    /// readiness (ADR 0014, ticket 0007; stories 25–28). Inspection only: it
    /// proves a controlled domain is dropped and changes nothing about any
    /// Commitment. It is what onboarding's test step and its retry call, and
    /// it can only ever make the daemon *less* willing to accept an activation.
    case validateEnforcement

    /// Acknowledge that the quiet end-of-Commitment moment has been shown,
    /// returning the authority from its expired tombstone to idle (ADR 0011).
    ///
    /// Inspection-adjacent: the transition it names starts from a Commitment
    /// that has *already ended*, and `CommitmentAuthorityMachine` ignores it in
    /// every other state — so there is no state in which this operation could
    /// make a running Commitment weaker. Without it the tombstone is forever:
    /// the daemon would greet every future launch with "Your Commitment ended"
    /// (issue: relaunch lands on the acknowledgment instead of the main
    /// screen), because the app-side dismissal was in-memory only.
    case acknowledgeExpiry

    /// Ask the daemon to bring the content filter configuration up *now*,
    /// rather than at the next arming-condition change.
    ///
    /// Exists for one moment in onboarding: the system-extension approval
    /// lands partway through step 2, and the daemon's last arming attempt —
    /// made when the user interface announced itself — failed against the
    /// unapproved extension and has nothing left to retry it. Without this
    /// nudge the first successful `saveToPreferences`, and with it macOS's
    /// filter-content consent alert, waits for the enforcement test — which
    /// then fails with the alert still on screen.
    ///
    /// Strengthen-direction by construction: it re-runs ``FilterArmingPolicy``
    /// over the same three conditions, and with the calling user interface's
    /// connection announced the answer is armed. It asserts nothing — whether
    /// the configuration took is read back from macOS, never from the request.
    case armFilterConfiguration

    /// Declare that this connection belongs to a Retreat presentation process,
    /// so the daemon arms the filter while a user interface is running
    /// (ADR 0014, stories 53–54).
    ///
    /// Inspection-adjacent, and one-way by construction: it can only say "a
    /// user interface is here". There is no counterpart saying one has gone,
    /// because that fact is the connection ending — which the system observes
    /// rather than the caller asserting. So this operation can arm the filter
    /// and can never disarm it, and even the absence it eventually implies is
    /// only one of three independent reasons to be armed, none of which an
    /// active Commitment needs.
    case announceUserInterface

    /// Selectors that, if they ever appeared on the daemon's wire surface,
    /// would mean Retreat had grown a way to weaken an active Commitment.
    /// ``DaemonOperation`` and the XPC protocols are tested against this list.
    public static let forbiddenVerbs: Set<String> = [
        "stop", "cancel", "pause", "resume", "suspend", "shorten", "reduce",
        "shrink", "remove", "delete", "revoke", "disable", "deactivate",
        "unblock", "allow", "exempt", "exception", "override", "bypass",
        "release", "unlock", "weaken", "skip", "snooze", "reset", "clear",
        "abort", "terminate", "end", "expire", "quit", "uninstall",
    ]
}
