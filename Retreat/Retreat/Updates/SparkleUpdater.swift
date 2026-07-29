import Foundation
import Sparkle

/// Sparkle 2, behind the seam (``UpdateDriving``) — the updater release
/// builds wire in (`RetreatApp.makeUpdater()`).
///
/// The shape holds Sparkle to ADR 0016's rule the same way ``NoUpdater``
/// holds nothing to it: every way Sparkle has of replacing a component is
/// intercepted here and turned into a question for the
/// ``installationDecider``, whose answer comes from a fresh
/// ``UpdateInstallationGate`` ruling. The driver itself decides nothing; it
/// only says *how* the update arrived (``UpdateOfferOrigin``), because that is
/// the one thing the decider cannot see from where it stands.
///
/// **The silent path is always taken over.** With automatic downloads on,
/// Sparkle stages an update and schedules it to install at the next quit —
/// with nobody asked, and with no fresh look at whether a Commitment has
/// begun since. Returning `true` from
/// `updater(_:willInstallUpdateOnQuit:immediateInstallationBlock:)` is what
/// removes that scheduled install: from then on the only way the update goes
/// in is the handed-over block, which the decider retains and releases behind
/// the gate. Returning `false` even once would leave a quit free to replace
/// components between one ruling and the next, which is exactly the ungated
/// moment ADR 0016 forbids. The cost is honest to state: while the block is
/// held, Sparkle stalls its checking cycle for this session; an update that
/// sits declined is raised again on the next launch, when Sparkle finds it
/// still staged and asks here again.
///
/// Verification is Sparkle's: the appcast item's EdDSA signature against
/// `SUPublicEDKey` (written into Info.plist by `Scripts/release.sh`), and the
/// download's Developer ID signature. A build without the key — every debug
/// build — could not verify an update, which is why debug builds wire
/// ``NoUpdater`` instead and this type is never asked to run unsigned.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than
/// the one CI builds with.
@MainActor
final class SparkleUpdater: NSObject, UpdateDriving {
    /// Weak, as the protocol requires: ``UpdateController`` owns its updater,
    /// and a strong reference back would be a cycle that outlives both.
    weak var installationDecider: (any UpdateInstallationDeciding)?

    /// The values ADR 0011 and ADR 0016 constrain, applied to `SPUUpdater`
    /// below and held by ``UpdaterConfigurationTests``.
    private let configuration: UpdaterConfiguration

    /// Sparkle's controller owns the `SPUUpdater` and the standard user
    /// driver — the UI a manual "Check for Updates…" shows. Built after
    /// `super.init()` because the updater's delegate is fixed at its own
    /// init, and the delegate is this object. Not started here: starting is
    /// deferred to the first preference write so the stored automatic-check
    /// preference is in place before Sparkle can ask its own first-launch
    /// permission question.
    private var updaterController: SPUStandardUpdaterController!

    private var updater: SPUUpdater { updaterController.updater }
    private var started = false

    init(configuration: UpdaterConfiguration = .retreat) {
        self.configuration = configuration
        super.init()

        updaterController = SPUStandardUpdaterController(
            startingUpdater: false,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        updater.automaticallyDownloadsUpdates = configuration.automaticallyDownloadsUpdates
        updater.sendsSystemProfile = configuration.sendsSystemProfile
        updater.updateCheckInterval = configuration.checkInterval
    }

    // MARK: - UpdateDriving

    func setChecksAutomatically(_ enabled: Bool) {
        updater.automaticallyChecksForUpdates = enabled
        // ``UpdateController`` applies the stored preference the moment it is
        // built, so this is where Sparkle starts — after the preference is
        // written, and therefore without Sparkle's own first-launch
        // permission prompt asking a question Settings already answers.
        startIfNeeded()
    }

    func checkNow() {
        startIfNeeded()
        updater.checkForUpdates()
    }

    var lastCheckDate: Date? { updater.lastUpdateCheckDate }

    private func startIfNeeded() {
        guard !started else { return }
        started = true
        updaterController.startUpdater()
    }

    // MARK: - The one question

    /// Routes a Sparkle hook to the decider, and acts on the answer only for
    /// the origin whose answer is the driver's to act on.
    private func ask(
        _ origin: UpdateOfferOrigin,
        about update: StagedUpdate,
        resuming install: @escaping @MainActor () -> Void
    ) {
        Task { [weak self] in
            guard let decider = self?.installationDecider else { return }
            let ruling = await decider.mayInstall(update, origin: origin, resuming: install)
            // `.userAccepted` and permitted: the person chose this install in
            // Sparkle's UI and the gate has no objection, so the postponed
            // relaunch resumes. On every other combination the resume is the
            // decider's, released only behind its own confirmation.
            if origin == .userAccepted, case .mayInstall = ruling { install() }
        }
    }
}

// MARK: - SPUUpdaterDelegate

extension SparkleUpdater: SPUUpdaterDelegate {
    /// The feed, answered from code rather than from an Info.plist entry a
    /// build step would have to write: one URL, stated once, held by a test
    /// (``UpdaterConfigurationTests``).
    nonisolated func feedURLString(for updater: SPUUpdater) -> String? {
        configuration.feedURL.absoluteString
    }

    /// The silent path: Sparkle downloaded an update on its own and would
    /// install it at the next quit. Always taken over — see the type comment
    /// for why `true` is unconditional.
    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let update = StagedUpdate(item)
        Task { @MainActor [weak self] in
            self?.ask(.stagedSilently, about: update) { immediateInstallHandler() }
        }
        return true
    }

    /// The interactive path: a person accepted the install in Sparkle's own
    /// UI, and Sparkle is about to relaunch. Postponed for exactly as long as
    /// one fresh gate ruling takes — the backstop that keeps even an accepted
    /// install from landing inside a Commitment that began after the click.
    nonisolated func updater(
        _ updater: SPUUpdater,
        shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvoking installHandler: @escaping () -> Void
    ) -> Bool {
        let update = StagedUpdate(item)
        Task { @MainActor [weak self] in
            self?.ask(.userAccepted, about: update) { installHandler() }
        }
        return true
    }
}

extension StagedUpdate {
    /// What the dialogs need from an appcast item, and nothing else.
    fileprivate init(_ item: SUAppcastItem) {
        self.init(
            version: item.displayVersionString,
            releaseNotesURL: item.releaseNotesURL ?? item.fullReleaseNotesURL
        )
    }
}
