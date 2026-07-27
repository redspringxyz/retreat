import Foundation
import RetreatIPC

/// What Retreat can see about its own background item beside the answer it did
/// not get (issue #79).
///
/// # The situation this exists for
///
/// Issue #82 moved the daemon's executable inside a wrapper bundle. Background
/// Task Management caches the program path of a registration rather than
/// re-reading it from the new bundle's launchd job, so an install carrying a
/// pre-#82 build keeps a record naming a program that is no longer there:
/// launchd has nothing to exec, no daemon runs, and `SMAppService` reports the
/// registration `enabled` throughout. Onboarding then said the background item
/// "may not be approved yet" and sent people to a switch that was already on.
///
/// # What this can prove, and what it cannot
///
/// **It cannot read the registered record.** The program path launchd holds is
/// readable only as root, or out of Background Task Management with `sfltool` —
/// neither is available to the app, so Retreat cannot compare the record against
/// its own bundle and cannot establish that the record is stale.
///
/// What it can establish is the two ordinary explanations *other than* a record
/// pointing elsewhere, and rule them out:
///
/// * macOS has not approved the background item — ``DaemonRegistration/State``
///   says so directly;
/// * this copy of Retreat cannot supply the program its own launchd job names —
///   ``DaemonRegistration/programIsPresent(forAppAt:)`` says so directly.
///
/// With both ruled out and the daemon still not answering within the call's
/// bounded deadline (issue #76), all Retreat honestly has is *"registered,
/// program present here, no answer"*. That is what ``approvedAndProgramPresent``
/// means and all it means. The copy derived from it names the likely cause as
/// likely and says outright that Retreat cannot read the record to be sure.
/// `nonisolated` is stated rather than inherited from the target's default
/// isolation: both readings are taken from `@Sendable` closures held by the
/// nonisolated seams that ask for them.
nonisolated enum BackgroundItemStartupEvidence: Hashable, Sendable {
    /// macOS reports the background item approved, *and* the program this
    /// bundle's own launchd job names is on disk here. Neither an approval nor a
    /// missing program explains a daemon that does not answer.
    case approvedAndProgramPresent

    /// Anything else. The daemon not answering is already explained by something
    /// Retreat can see, or Retreat cannot see far enough to narrow it — either
    /// way this adds nothing to what the answer itself said.
    case narrowsNothing

    /// Weighs the two facts. Deliberately total: any state but `enabled`, or any
    /// bundle that cannot supply its own program, leaves the diagnosis where it
    /// was.
    static func weighing(
        registration: DaemonRegistration.State,
        programIsPresent: Bool
    ) -> BackgroundItemStartupEvidence {
        registration == .enabled && programIsPresent ? .approvedAndProgramPresent : .narrowsNothing
    }

    /// The real reading: `SMAppService`'s status for this app's daemon, and this
    /// app's own copy of the program its launchd job names.
    ///
    /// Both reads are unprivileged and cheap, and both are taken *after* a call
    /// has already failed — nothing here probes anything on its own.
    static func detected(
        bundleAt bundleURL: URL = Bundle.main.bundleURL
    ) -> BackgroundItemStartupEvidence {
        weighing(
            registration: DaemonRegistration.state,
            programIsPresent: DaemonRegistration.programIsPresent(forAppAt: bundleURL)
        )
    }
}

// MARK: - When Retreat may try to fix it itself (issue #93)

nonisolated extension BackgroundItemStartupEvidence {
    /// Whether the failure this evidence was read for warrants one attempt to
    /// re-bootstrap the registration (``DaemonRegistration/rebootstrap()``)
    /// before the state is named to anyone.
    ///
    /// Issue #93's log timeline proved the state this evidence narrows to —
    /// approved, program present, nothing answering — can be cleared by
    /// re-bootstrapping the registration: a plain uninstall → reinstall left
    /// the record approved and the daemon never bootstrapped, and the System
    /// Settings toggle (an unregister and register by another hand) brought it
    /// up, consent prompt and all. So before Retreat shows anyone the recovery
    /// steps, it makes that same move itself, once, and asks again.
    ///
    /// # Why this cannot disturb a Commitment
    ///
    /// A re-bootstrap bounces the daemon, and the daemon must never be bounced
    /// casually while a Commitment could be running (issue #79). The app
    /// cannot check that directly — the durable Commitment record is
    /// root-owned and unreadable from here — so the gate is built from what
    /// the app *can* establish:
    ///
    /// * **Only the unreachable answer qualifies.** The answers that prove a
    ///   daemon process exists — it took the request and went silent
    ///   (`daemonDidNotAnswer`), or it answered and could not be trusted
    ///   (`notAuthorized`) — never warrant an attempt: a process that spoke
    ///   could be enforcing, and Retreat does not bounce a component it cannot
    ///   rule out. Unreachable is the weakest of the three claims, though not
    ///   proof of absence: issue #79's first observation showed a still-running
    ///   older daemon can present as unreachable too, which is why the next
    ///   two points carry the rest of the weight.
    /// * **Both callers sit before any Commitment this app could know about.**
    ///   Onboarding's enforcement test runs behind the setup gate, before a
    ///   first Commitment can be started; the activation readiness check is
    ///   the refusal that precedes every activation, so reaching its failure
    ///   path means no activation happened.
    /// * **The residual is covered by design, not by this gate.** If an older
    ///   daemon Retreat cannot see is behind the silence, a bounce still
    ///   cannot stop, shorten, or narrow anything: the durable record is
    ///   root-owned and untouched, a restarted daemon recovers it and re-arms,
    ///   and a daemon restart is already inside what enforcement is designed
    ///   to survive (stories 55–59). Nor is this a lever a person can pull: the
    ///   attempt fires only when the daemon is unreachable from the app, which
    ///   no unprivileged action can bring about on a healthy install.
    ///
    /// **Once per observation.** The caller attempts at most once, then re-runs
    /// the same bounded check (issue #76); a second silence falls through to
    /// the named state and its steps. No loop, no cadence.
    func warrantsRebootstrap(after error: DaemonError) -> Bool {
        guard case .daemonUnavailable = error else { return false }
        return self == .approvedAndProgramPresent
    }
}

// MARK: - Narrowing the two vocabularies

/// The one narrowing rule, applied to both vocabularies from one place so
/// onboarding and activation cannot come to different conclusions from the same
/// evidence (ui-spec §2 principle 6).
///
/// **Only the unreachable answer is narrowed.** "Nothing is there to talk to",
/// corroborated by an approval and a program that are both in place, supports
/// naming a background item that never started. Silence *after* the request was
/// accepted (``DaemonError/daemonDidNotAnswer(afterSeconds:)``) does not:
/// something took that request, so saying it never started would be a claim
/// Retreat cannot back, and issue #76's copy already names that state honestly.
nonisolated extension EnforcementTestObstacle {
    func narrowed(by evidence: BackgroundItemStartupEvidence) -> EnforcementTestObstacle {
        guard self == .daemonUnavailable, evidence == .approvedAndProgramPresent else {
            return self
        }
        return .daemonApprovedButNotRunning
    }
}

nonisolated extension ActivationRefusalCause {
    func narrowed(by evidence: BackgroundItemStartupEvidence) -> ActivationRefusalCause {
        guard self == .daemonUnavailable, evidence == .approvedAndProgramPresent else {
            return self
        }
        return .daemonApprovedButNotRunning
    }
}
