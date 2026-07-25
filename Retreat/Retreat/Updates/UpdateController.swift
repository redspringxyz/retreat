import Foundation
import RetreatCore
import RetreatIPC

/// The updater's one decision, and the only place in Retreat where a component
/// can be replaced (ADR 0016, ticket 0015).
///
/// It sits between the updater and the daemon and does three things:
///
/// 1. **Answers the updater** when it has staged an update and wants to
///    replace what is running. The answer comes from ``UpdateInstallationGate``
///    over a status fetched for the occasion, so it reflects what the daemon
///    says *now* rather than what some surface was last pushed.
/// 2. **Holds the deferral** — the updater's own resume closure — for as long
///    as the Commitment lasts, and explains the wait once, in the Dialogs
///    wireframe's words.
/// 3. **Offers the install** when the daemon reports the Commitment over. The
///    person confirms; nothing is replaced behind their back, and nothing is
///    replaced without the gate being asked again first.
///
/// **What it cannot do.** It cannot start, strengthen, extend or end a
/// Commitment: the only method it calls on the authority is `status()`. It
/// cannot install on its own initiative either — the resume closure comes
/// *from* the updater and exists only between a deferral and its release. The
/// composition is deliberate: withholding an installation is a capability
/// Retreat needs, and causing one out of turn is not.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
final class UpdateController: AutomaticUpdateChecking, UpdateInstallationDeciding {
    private let driver: any UpdateDriving
    private let authority: any CommitmentAuthorityClient
    private let notices: any UpdateNoticePresenting

    /// What is on disk and waiting, or `nil` when nothing has been staged.
    private(set) var stagedUpdate: StagedUpdate?

    /// Why the staged update has not been installed, or `nil` when nothing is
    /// being withheld.
    private(set) var deferralCause: UpdateDeferralCause?

    /// The updater's resume: invoking it replaces components and relaunches.
    ///
    /// **The one dangerous value in this ticket**, and the reason everything
    /// else is shaped the way it is. It is only ever assigned from a deferral,
    /// only ever invoked by ``offerInstallation()``, and that method asks the
    /// daemon on the line before it.
    private var resumeInstallation: (@MainActor () -> Void)?

    /// The version the deferral dialog has already explained, so a re-check
    /// that re-offers the same update does not say it again.
    private var explainedVersion: String?

    /// Whether the person has been asked since the Commitment ended and said
    /// Later. A staged update stays installable; it just stops asking.
    private var hasDeclinedInstallation = false

    /// The offer in flight, so a burst of status pushes cannot stack prompts.
    private var offer: Task<Void, Never>?

    init(
        driver: any UpdateDriving,
        authority: any CommitmentAuthorityClient,
        notices: any UpdateNoticePresenting,
        checksAutomatically: Bool
    ) {
        self.driver = driver
        self.authority = authority
        self.notices = notices

        driver.installationDecider = self
        // The stored preference, applied at start-up: a Retreat told not to
        // look does not look on the next launch either (ticket 0013).
        driver.setChecksAutomatically(checksAutomatically)
    }

    // MARK: - Settings (ticket 0013's seam)

    func setChecksAutomatically(_ enabled: Bool) {
        driver.setChecksAutomatically(enabled)
    }

    // MARK: - The gate

    func mayInstall(
        _ update: StagedUpdate,
        resuming install: @escaping @MainActor () -> Void
    ) async -> UpdateInstallationRuling {
        if stagedUpdate?.version != update.version {
            // A newer version is a new thing to say, and a new thing to ask
            // about.
            hasDeclinedInstallation = false
        }
        stagedUpdate = update

        switch UpdateInstallationGate.ruling(for: await currentStatus()) {
        case .mayInstall:
            // Nothing is running. The updater proceeds under its own flow,
            // which asks before it relaunches; Retreat adds no dialog to it.
            deferralCause = nil
            resumeInstallation = nil
            return .mayInstall

        case .deferred(let cause):
            deferralCause = cause
            resumeInstallation = install
            explainDeferral(of: update, cause: cause)
            return .deferred(cause)
        }
    }

    /// Adopts a status push, and offers a withheld installation once the
    /// daemon says the Commitment is over.
    ///
    /// The push is a *trigger*, never an authorization: what it says is checked
    /// against the daemon again before anything is replaced, so a stale or
    /// replayed status cannot release an installation the daemon would refuse.
    func apply(_ status: DaemonStatus) {
        guard resumeInstallation != nil, !hasDeclinedInstallation, offer == nil else { return }
        guard case .mayInstall = UpdateInstallationGate.ruling(for: status) else { return }

        offer = Task { [weak self] in
            await self?.offerInstallation()
            self?.offer = nil
        }
    }

    // MARK: - Installing, once there is nothing to interrupt

    /// Asks, then installs — with the gate consulted on both sides of the
    /// question.
    ///
    /// Twice, because a confirmation stays on screen for as long as a person
    /// takes to read it, and a Commitment can begin in that time. The second
    /// check is the last thing to happen before the resume is invoked; there is
    /// no `await` between them for a new Commitment to slip through.
    private func offerInstallation() async {
        guard let update = stagedUpdate, resumeInstallation != nil else { return }
        guard case .mayInstall = UpdateInstallationGate.ruling(for: await currentStatus())
        else { return }

        guard notices.confirmInstallation(UpdateCopy.installPrompt(for: update)) else {
            // "Later" keeps the update staged and installable. It is not
            // discarded, and it is not asked about again this session.
            hasDeclinedInstallation = true
            return
        }

        guard case .mayInstall = UpdateInstallationGate.ruling(for: await currentStatus())
        else { return }

        let install = resumeInstallation
        resumeInstallation = nil
        deferralCause = nil
        install?()
    }

    /// The daemon's answer, or `nil` when it did not give one — which the gate
    /// reads as "defer", never as "nothing is running".
    private func currentStatus() async -> DaemonStatus? {
        try? await authority.status()
    }

    private func explainDeferral(of update: StagedUpdate, cause: UpdateDeferralCause) {
        guard explainedVersion != update.version else { return }
        explainedVersion = update.version
        notices.show(UpdateCopy.deferralNotice(for: update, cause: cause))
    }
}

/// How the two update dialogs reach a screen.
///
/// A seam for the same reason ``RetreatAppDelegate/confirmQuit`` is one: a
/// modal cannot be put in front of a test process, and a rule that can only be
/// checked by looking at it is a rule nothing is checking.
@MainActor
protocol UpdateNoticePresenting {
    /// The Dialogs wireframe's §5 notice: an update is staged and waiting.
    func show(_ notice: DeferredUpdateNotice)

    /// The post-expiry question. Synchronous, because the answer decides
    /// whether the very next line replaces the running app.
    func confirmInstallation(_ prompt: UpdateInstallPrompt) -> Bool
}
