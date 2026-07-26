import Foundation

/// How long a client waits for the daemon to answer one request before it calls
/// the silence what it is: no answer.
///
/// **Why a deadline has to exist at all.** `NSXPCConnection` has no call
/// timeout. When launchd has the Mach service registered but the daemon cannot
/// spawn — a stale bundle bookmark, an AMFI kill, an update caught half-way —
/// a request is queued rather than delivered, and it neither completes nor
/// fails. Every caller waits forever (issue #76): onboarding's enforcement test
/// spun on "Trying to reach the test domain…", and the privileged uninstaller
/// hung on its opening `status()` so the durable-record fallback that exists
/// precisely for "the daemon is not running" was never reached. A queued-forever
/// call *is* the daemon not answering, and nothing below this type could see it.
///
/// **A deadline is never a permission.** Reaching one raises
/// ``DaemonError/daemonDidNotAnswer(afterSeconds:)``, which is no answer rather
/// than a verdict Retreat invented, and every caller treats it exactly as it
/// treats a daemon it could not reach: the uninstaller falls to the root-owned
/// record on disk, which itself refuses when it cannot be read (story 61);
/// onboarding's end-to-end test does not pass; activation is refused. The one
/// documented place where absent evidence permits anything is ADR 0018's
/// fail-open inside the daemon, and no client deadline reaches it.
public struct DaemonCallDeadlines: Hashable, Sendable {
    /// Every operation except the end-to-end enforcement validation.
    ///
    /// Five seconds. A healthy call is a local IPC round trip — milliseconds —
    /// so this is three orders of magnitude of headroom, and the only
    /// legitimately slow case is a daemon that is starting up (its own start-up
    /// ordering is itself bounded, at ten seconds, before it begins answering).
    /// A call that lands inside that window gets "no answer", which is true of
    /// that moment and which every surface renders as can't-reach and retries —
    /// bounded and self-healing, rather than a window frozen on a daemon that
    /// may never come.
    public var ordinary: Duration

    /// ADR 0014's end-to-end check, which legitimately takes tens of seconds and
    /// must not be cut short by a deadline meant for a status query.
    ///
    /// Thirty seconds, derived from the check's own budget rather than guessed:
    /// `EnforcementValidator` makes two sequential connection attempts at its
    /// five-second timeout each (10s), after asking the filter path for
    /// readiness and lending the provider a validation probe — and the lending
    /// window is capped at `ValidationProbe.maximumDuration`, twenty seconds, so
    /// a check that runs materially past that is measuring nothing anyway. Thirty
    /// leaves room for slow arming on top of the twenty-second cap while keeping
    /// the wait finite. The numbers are quoted rather than imported because
    /// `RetreatAuthority` depends on this module and not the other way round.
    public var enforcementValidation: Duration

    public init(
        ordinary: Duration = .seconds(5),
        enforcementValidation: Duration = .seconds(30)
    ) {
        self.ordinary = ordinary
        self.enforcementValidation = enforcementValidation
    }

    /// What every surface that shows a person something uses.
    public static let `default` = DaemonCallDeadlines()

    /// The privileged uninstaller's, which is shorter on purpose.
    ///
    /// Two seconds. The uninstaller has a better-informed fallback than waiting:
    /// the root-owned durable record is on local disk, it answers the same
    /// question, and it refuses when it cannot be read — so time spent waiting
    /// on a silent daemon buys nothing but a hung terminal. Two seconds is still
    /// hundreds of round trips for a daemon that is actually there.
    public static let uninstaller = DaemonCallDeadlines(ordinary: .seconds(2))
}

extension Duration {
    /// This duration in seconds, for the diagnostics that have to name the
    /// number they waited.
    var inSeconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) * 1e-18
    }
}
