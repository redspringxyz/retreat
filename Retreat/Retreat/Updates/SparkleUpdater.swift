import Foundation
import Sparkle
import os

/// SUAllowsAutomaticUpdates is false in the bundle. Sparkle may install a
/// silently staged update on quit even when its delegate returns true.
/// Keep the legacy staging callback for updates downloaded by older builds.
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

    // Sparkle's synchronous delegate requirements are nonisolated.
    private nonisolated let offersAllowed = OSAllocatedUnfairLock(initialState: false)

    func setOffersAllowed(_ allowed: Bool) {
        offersAllowed.withLock { $0 = allowed }
    }

    init(configuration: UpdaterConfiguration? = nil) {
        let configuration = configuration ?? .retreat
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

    /// Sparkle supplies an Objective-C block without concurrency annotations.
    /// Transfer ownership once and invoke only on the main actor.
    private nonisolated static func oneShot(_ block: @escaping () -> Void) -> @MainActor @Sendable () -> Void {
        let pending = OSAllocatedUnfairLock<(() -> Void)?>(uncheckedState: block)
        return {
            let action = pending.withLockUnchecked { value in
                defer { value = nil }
                return value
            }
            action?()
        }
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

    nonisolated func updater(
        _ updater: SPUUpdater,
        shouldProceedWithUpdate item: SUAppcastItem,
        updateCheck: SPUUpdateCheck
    ) throws {
        guard offersAllowed.withLock({ $0 }) else {
            throw NSError(domain: "Retreat.Updates", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "Check again when Retreat can confirm there’s no active Commitment."
            ])
        }
    }

    nonisolated func updater(_ updater: SPUUpdater, didAbortWithError error: Error) {
        Task { @MainActor [weak self] in await self?.installationDecider?.installationAborted() }
    }

    nonisolated func updater(
        _ updater: SPUUpdater,
        willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock immediateInstallHandler: @escaping () -> Void
    ) -> Bool {
        let update = StagedUpdate(item)
        let resume = Self.oneShot(immediateInstallHandler)
        Task { @MainActor [weak self] in
            self?.ask(.stagedSilently, about: update, resuming: resume)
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
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        let update = StagedUpdate(item)
        let resume = Self.oneShot(installHandler)
        Task { @MainActor [weak self] in
            self?.ask(.userAccepted, about: update, resuming: resume)
        }
        return true
    }
}

extension StagedUpdate {
    /// What the dialogs need from an appcast item, and nothing else.
    fileprivate nonisolated init(_ item: SUAppcastItem) {
        self.init(
            version: item.displayVersionString,
            releaseNotesURL: item.releaseNotesURL ?? item.fullReleaseNotesURL
        )
    }
}
