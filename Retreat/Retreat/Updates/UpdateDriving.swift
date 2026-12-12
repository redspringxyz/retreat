import Foundation

/// Automatic discovery follows the user's preference. Only offer updates
/// while idle, then require a new daemon reservation before relaunch.
@MainActor
protocol UpdateDriving: AnyObject, AutomaticUpdateChecking {
    func setOffersAllowed(_ allowed: Bool)

    /// Who is asked before anything is replaced. Held weakly by
    /// implementations: the controller owns the updater, not the other way
    /// round.
    var installationDecider: (any UpdateInstallationDeciding)? { get set }
}

/// The question an updater must ask before it replaces anything.
@MainActor
protocol UpdateInstallationDeciding: AnyObject {
    func installationAborted() async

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

    func setOffersAllowed(_ allowed: Bool) {}

    func checkNow() {
        manualChecks += 1
    }

    var lastCheckDate: Date? { nil }
}
