import Foundation

/// The updater, as far as Retreat is concerned.
///
/// **It has no install verb.** The only way anything gets replaced is that the
/// updater itself, having downloaded and staged an update, asks its
/// ``installationDecider`` whether it may proceed, and is handed back a
/// permission or a refusal. Retreat can therefore *withhold* an installation
/// and can never *cause* one out of turn — which is ADR 0016's rule expressed
/// as a shape rather than as a check somebody has to remember to write. It is
/// the same device ``AutomaticUpdateChecking`` uses one layer up, so that
/// neither Settings nor the updater seam is a path to replacing the daemon
/// mid-Commitment.
///
/// **Sparkle 2 is the implementation** (ADR 0008: direct distribution means
/// Retreat owns its update path, and Sparkle is the standard for it) —
/// ``SparkleUpdater``, which release builds wire in. This protocol is shaped
/// to its API:
///
/// - ``setChecksAutomatically(_:)`` is `SPUUpdater.automaticallyChecksForUpdates`.
/// - ``installationDecider`` is asked from both of Sparkle's ways of arriving
///   with an update, and the ``UpdateOfferOrigin`` says which:
///
///   `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` is the
///   silent path — Sparkle downloaded the update on its own and would install
///   it at quit with nobody asked. The driver *always* returns `true` there:
///   returning `false` even once would let a quit replace components between
///   one gate ruling and the next, which is exactly the ungated moment ADR
///   0016 forbids. The installation block it hands over installs and
///   relaunches with no further UI, so it is offered as `.stagedSilently` and
///   nothing invokes it until a person has confirmed.
///
///   `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)` is the
///   interactive path — a person has already accepted the install in
///   Sparkle's own UI — so it is offered as `.userAccepted`, and a permitted
///   install proceeds without being asked twice. It fires after someone has
///   accepted an install, which is too late to be the first thing a person is
///   told during a Commitment; the deferral explanation still comes from the
///   gate's answer.
/// - `updater(_:mayPerform:)` is left alone. Blocking the *check* would defer
///   discovery as well as installation, which ADR 0016 does not ask for and
///   which would only make the post-expiry install a download rather than a
///   copy.
///
/// ``NoUpdater`` remains the debug and test wiring: an unsigned development
/// build could not verify a downloaded update anyway, so it accepts the
/// preference and looks for nothing.
@MainActor
protocol UpdateDriving: AnyObject, AutomaticUpdateChecking {
    /// Who is asked before anything is replaced. Held weakly by
    /// implementations: the controller owns the updater, not the other way
    /// round.
    var installationDecider: (any UpdateInstallationDeciding)? { get set }
}

/// The question an updater must ask before it replaces anything.
@MainActor
protocol UpdateInstallationDeciding: AnyObject {
    /// - Parameters:
    ///   - update: what is on disk and ready.
    ///   - origin: who has already been asked. `.userAccepted` means a person
    ///     chose the install in the updater's own UI, and a `.mayInstall`
    ///     ruling is the driver's to act on. `.stagedSilently` means nobody
    ///     has been asked: the decider keeps the resume whatever the ruling,
    ///     and the driver must not invoke anything itself.
    ///   - install: the updater's own resume — invoking it replaces components
    ///     and relaunches. Retained only until the decider releases it, and
    ///     invoked only on the line after a fresh ``UpdateInstallationGate``
    ///     ruling.
    /// - Returns: the gate's answer — whether a replacement is permitted now.
    func mayInstall(
        _ update: StagedUpdate,
        origin: UpdateOfferOrigin,
        resuming install: @escaping @MainActor () -> Void
    ) async -> UpdateInstallationRuling
}

/// The updater in a process that has none.
///
/// Three of them: the test host, SwiftUI previews, and debug builds of the
/// app. It accepts the preference, remembers it, and looks for nothing, which
/// is the honest behaviour for a build that could not verify a downloaded
/// update anyway (ADR 0008 wants a signed, notarized update path; an unsigned
/// development build has none). Release builds wire ``SparkleUpdater``
/// instead (`RetreatApp.makeUpdater()`).
///
/// Everything *around* it is real: the gate, the dialogs, the offer and their
/// tests all run against this seam, so the rule is proven without Sparkle in
/// the room.
@MainActor
final class NoUpdater: UpdateDriving {
    /// Weak, as the protocol requires: ``UpdateController`` owns its updater,
    /// and a strong reference back would be a cycle that outlives both.
    weak var installationDecider: (any UpdateInstallationDeciding)?

    private(set) var checksAutomatically = false

    /// Manual checks asked for, counted so a test can see the request went
    /// through the seam. Nothing is looked for, so ``lastCheckDate`` honestly
    /// stays `nil` — this updater has never completed a check.
    private(set) var manualChecks = 0

    /// `nonisolated` so it can be a default argument: this type is
    /// `@MainActor`, and a default argument is evaluated in the caller's
    /// context, which need not be.
    nonisolated init() {}

    func setChecksAutomatically(_ enabled: Bool) {
        checksAutomatically = enabled
    }

    func checkNow() {
        manualChecks += 1
    }

    var lastCheckDate: Date? { nil }
}
