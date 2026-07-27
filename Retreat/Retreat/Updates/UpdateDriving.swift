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
/// **Sparkle 2 is the intended implementation** (ADR 0008: direct distribution
/// means Retreat owns its update path, and Sparkle is the standard for it), and
/// this protocol is shaped to its API:
///
/// - ``setChecksAutomatically(_:)`` is `SPUUpdater.automaticallyChecksForUpdates`.
/// - ``installationDecider`` is answered from
///   `SPUUpdaterDelegate.updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)`.
///   With automatic downloads on, that is where Sparkle says it has an update
///   staged and is about to install it; returning `true` stalls its cycle and
///   hands over the installation block, which a host may hold indefinitely.
///   That block is the closure
///   ``UpdateInstallationDeciding/mayInstall(_:resuming:)`` retains.
///
///   `updater(_:shouldPostponeRelaunchForUpdate:untilInvokingBlock:)` is the
///   same answer for the interactive path — a user-initiated check where
///   Sparkle has already shown its own UI — and is deliberately *not* the
///   primary hook: it fires after someone has accepted an install, which is too
///   late to be the first thing a person is told during a Commitment.
/// - `updater(_:mayPerform:)` is left alone. Blocking the *check* would defer
///   discovery as well as installation, which ADR 0016 does not ask for and
///   which would only make the post-expiry install a download rather than a
///   copy.
///
/// Sparkle is *not linked yet*: it needs a Developer ID-signed build, an
/// EdDSA-signed appcast and somewhere to host it, none of which exist until
/// ticket 0016 (issue #32). Linking it now would add a binary dependency no
/// test could exercise and a feed no build could verify. See
/// `docs/design/updates.md` for the adoption checklist; until it is done the
/// shipping app is wired to ``NoUpdater``.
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
    ///   - install: the updater's own resume — invoking it replaces components
    ///     and relaunches. Retained only while a deferral lasts, and invoked
    ///     only on the line after a fresh ``UpdateInstallationGate`` ruling.
    /// - Returns: whether the updater may proceed now.
    func mayInstall(
        _ update: StagedUpdate,
        resuming install: @escaping @MainActor () -> Void
    ) async -> UpdateInstallationRuling
}

/// The updater in a process that has none.
///
/// Three of them: the test host, SwiftUI previews, and — until ticket 0016
/// links Sparkle — the shipping app. It accepts the preference, remembers it,
/// and looks for nothing, which is the honest behaviour for a build that could
/// not verify a downloaded update anyway (ADR 0008 wants a signed, notarized
/// update path; an unsigned development build has none).
///
/// Everything *around* it is real: the gate, the dialogs, the post-expiry
/// prompt and their tests all run against this seam, so adopting Sparkle is a
/// change of one composition line rather than of the rule.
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
