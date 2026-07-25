import Foundation
import RetreatCore

/// Why removal is being refused — and, when Retreat knows, until when.
public enum UninstallRefusalCause: Hashable, Sendable {
    /// A Commitment is running. The End Time travels with the cause so the
    /// refusal can say when removal becomes available without asking again
    /// (ADR 0001, story 61).
    case commitmentActive(endsAt: ProjectedEndTime)

    /// Retreat could not see whether a Commitment is running. Refusing is the
    /// only honest reading: the alternative is dismantling the components that
    /// enforce a Commitment which may well exist.
    case enforcementStateUnknown
}

/// Whether the enforcement components may be taken off this Mac right now.
public enum UninstallRuling: Hashable, Sendable {
    /// Nothing is running. The supported uninstall may proceed.
    case mayUninstall

    /// Something is running, or Retreat cannot see whether something is.
    case refused(UninstallRefusalCause)

    public var isRefused: Bool {
        if case .refused = self { return true }
        return false
    }
}

/// ADR 0001's uninstall rule, as one pure function.
///
/// **Where this is asked matters more than what it says.** The rule is not the
/// in-app menu item hiding itself: the same function is asked again inside the
/// root-privileged process that actually removes anything
/// (`PrivilegedUninstall`, run as `RetreatDaemon --uninstall`), over state only
/// root can read. A person who skips the user interface entirely and runs the
/// uninstaller by hand meets the same refusal, which is what "daemon-enforced"
/// has to mean for it to be worth anything (story 61).
///
/// It lives in `RetreatIPC` rather than in the app so that both askers are
/// asking the same question. It is pure, and therefore askable twice — the
/// coordinator asks once before its confirmation goes on screen and again after
/// it comes back, because a dialog stays open for as long as a person takes to
/// read it and a Commitment can start in that time.
///
/// This is deliberately *not* an operation on the daemon's XPC surface. That
/// surface is enumerated and proven free of any verb that could dismantle
/// enforcement (``DaemonOperation``), and a gated remove-everything call would
/// trade that structural property for a runtime check. See
/// `docs/distribution.md` § "Why uninstall is not an XPC operation".
public enum UninstallGate {
    /// - Parameter status: the daemon's answer, or `nil` when it did not give
    ///   one. `nil` is not "no Commitment"; it is "no answer", and it refuses.
    public static func ruling(for status: DaemonStatus?) -> UninstallRuling {
        guard let status else { return .refused(.enforcementStateUnknown) }

        switch status.commitment {
        case .active(let active):
            // Health does not enter into it. A Degraded Commitment is still a
            // Commitment being retried until its End Time (ADR 0018), and
            // removing the components doing the retrying is precisely the
            // everyday bypass story 61 exists to close.
            return .refused(.commitmentActive(endsAt: active.projectedEndTime))

        case .idle, .expired:
            return .mayUninstall
        }
    }
}
