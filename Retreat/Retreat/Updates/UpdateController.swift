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

    /// What the deferral dialog has already explained, so a re-check that
    /// re-offers the same update does not say the same thing again.
    ///
    /// The *cause* is part of the key, not just the version: an update first
    /// deferred because the daemon was unreachable was explained without an End
    /// Time, and when the daemon comes back with a Commitment running there is
    /// something new and more useful to say about the same version.
    private var explained: (version: String, cause: UpdateDeferralCause)?

    /// Whether the person has been asked since the update was last offered and
    /// said Later. A staged update stays installable; it just stops asking
    /// until the updater raises it again.
    private var hasDeclinedInstallation = false

    /// The offer in flight, so a burst of status pushes cannot stack prompts.
    private var offer: Task<Void, Never>?

    /// Waits until there is nothing on screen the offer would interrupt — the
    /// end-of-Commitment acknowledgment in particular, which stays until
    /// dismissed and which nothing is allowed to fire over (ux-overhaul
    /// wireframes, The end of a Commitment).
    private let awaitQuietMoment: @MainActor () async -> Void

    init(
        driver: any UpdateDriving,
        authority: any CommitmentAuthorityClient,
        notices: any UpdateNoticePresenting,
        checksAutomatically: Bool,
        awaitQuietMoment: @escaping @MainActor () async -> Void = {}
    ) {
        self.awaitQuietMoment = awaitQuietMoment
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

    func checkNow() {
        driver.checkNow()
    }

    var lastCheckDate: Date? { driver.lastCheckDate }

    // MARK: - The gate

    func mayInstall(
        _ update: StagedUpdate,
        origin: UpdateOfferOrigin,
        resuming install: @escaping @MainActor () -> Void
    ) async -> UpdateInstallationRuling {
        // Being asked at all is a fresh offer — a new version, or the updater
        // raising the same one on a later check — so an earlier "Later" is
        // spent. Without this, one decline would silence the update until the
        // app was relaunched.
        hasDeclinedInstallation = false
        stagedUpdate = update

        switch UpdateInstallationGate.ruling(for: try? await authority.status()) {
        case .mayInstall:
            deferralCause = nil
            switch origin {
            case .userAccepted:
                // The person chose this install in the updater's own UI and
                // nothing is running: the ruling is the driver's to act on,
                // and Retreat adds no second dialog to it.
                resumeInstallation = nil
                return .mayInstall

            case .stagedSilently:
                // Nothing is running, but nobody has been asked either — and
                // the resume this origin hands over installs and relaunches
                // with no further UI. So the resume is held and the same
                // offer the post-Commitment path uses asks now.
                resumeInstallation = install
                scheduleOffer()
                return .mayInstall
            }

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
        guard resumeInstallation != nil, !hasDeclinedInstallation else { return }
        guard case .mayInstall = UpdateInstallationGate.ruling(for: status) else { return }

        scheduleOffer()
    }

    /// One offer at a time, however it was triggered — a status push ending a
    /// deferral, or a silently staged update arriving with nothing running.
    private func scheduleOffer() {
        guard offer == nil else { return }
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
        // The end-of-Commitment moment is the user's to close; the offer
        // waits its turn rather than firing over it.
        await awaitQuietMoment()
        guard await daemonPermitsInstallation() else { return }

        guard notices.confirmInstallation(UpdateCopy.installPrompt(for: update, after: deferralCause))
        else {
            // "Later" keeps the update staged and installable. It is not
            // discarded, and it is not asked about again until the updater
            // offers it again.
            hasDeclinedInstallation = true
            return
        }

        guard await daemonPermitsInstallation() else { return }

        // Nothing suspends between the ruling above and the resume below.
        let install = resumeInstallation
        resumeInstallation = nil
        deferralCause = nil
        install?()
    }

    /// Asks the daemon, now, and rules on the answer.
    ///
    /// One method rather than two spellings of the same three lines, so the
    /// property that matters — *every* release of an installation is preceded
    /// by this exact question — is visible at both call sites. A daemon that
    /// does not answer produces `nil`, which the gate reads as "defer", never
    /// as "nothing is running".
    private func daemonPermitsInstallation() async -> Bool {
        let status = try? await authority.status()
        guard case .mayInstall = UpdateInstallationGate.ruling(for: status) else { return false }
        return true
    }

    private func explainDeferral(of update: StagedUpdate, cause: UpdateDeferralCause) {
        guard explained?.version != update.version || explained?.cause != cause else { return }
        explained = (update.version, cause)
        notices.show(UpdateCopy.deferralNotice(for: update, cause: cause))
    }
}
