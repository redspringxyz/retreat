import Foundation
import RetreatCore
import RetreatIPC

/// Holds deferred Sparkle callbacks and serializes installation with daemon
/// activation. An idle observation can prompt, only a lease can resume.
@MainActor
final class UpdateController: AutomaticUpdateChecking, UpdateInstallationDeciding {
    private var reservation: UUID?
    private var resumingHandoff = false
    private let handoff: UpdateHandoff?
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
        handoff: UpdateHandoff? = nil,
        awaitQuietMoment: @escaping @MainActor () async -> Void = {}
    ) {
        self.awaitQuietMoment = awaitQuietMoment
        self.handoff = handoff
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
                guard await reserveInstallation() else {
                    deferralCause = .enforcementStateUnknown
                    resumeInstallation = install
                    explainDeferral(of: update, cause: .enforcementStateUnknown)
                    return .deferred(.enforcementStateUnknown)
                }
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
        let supportsMaintenance = status.compatibility?.isCompatibleWithClient == true
            && status.compatibility?.capabilities.contains("maintenance") == true
        if supportsMaintenance, !resumingHandoff, let handoff,
            let id = handoff.previousReservation(for: status.compatibility?.build) {
            resumingHandoff = true
            Task {
                defer { resumingHandoff = false }
                if (try? await authority.maintenance(.finish(id))) != nil {
                    handoff.clear(id)
                }
            }
        }
        driver.setOffersAllowed(!status.isActive && reservation == nil && supportsMaintenance)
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
        guard await daemonPermitsInstallation(), !Task.isCancelled, stagedUpdate == update else { return }

        guard notices.confirmInstallation(UpdateCopy.installPrompt(for: update, after: deferralCause))
        else {
            // "Later" keeps the update staged and installable. It is not
            // discarded, and it is not asked about again until the updater
            // offers it again.
            hasDeclinedInstallation = true
            return
        }

        guard await reserveInstallation() else {
            deferralCause = .enforcementStateUnknown
            explainDeferral(of: update, cause: .enforcementStateUnknown)
            return
        }

        guard !Task.isCancelled, stagedUpdate == update else {
            await installationAborted()
            return
        }
        let install = resumeInstallation
        resumeInstallation = nil
        deferralCause = nil
        install?()
    }

    /// A fresh status permits showing the prompt, never installing on its own.
    private func daemonPermitsInstallation() async -> Bool {
        let status = try? await authority.status()
        guard case .mayInstall = UpdateInstallationGate.ruling(for: status) else { return false }
        return true
    }

    func markDisconnected() {
        driver.setOffersAllowed(false)
    }

    /// The daemon grants the lease and checks its durable state in one turn.
    /// Successful relaunch loses the client, so the daemon also bounds the lease.
    private func reserveInstallation() async -> Bool {
        guard reservation == nil else { return false }
        let id = UUID()
        guard let status = try? await authority.maintenance(.reserve(id)), !status.isActive else {
            return false
        }
        reservation = id
        handoff?.record(id)
        driver.setOffersAllowed(false)
        return true
    }

    func installationAborted() async {
        offer?.cancel()
        resumeInstallation = nil
        stagedUpdate = nil
        deferralCause = nil
        guard let id = reservation else { return }
        reservation = nil
        handoff?.clear(id)
        if let status = try? await authority.maintenance(.finish(id)) { apply(status) }
    }

    private func explainDeferral(of update: StagedUpdate, cause: UpdateDeferralCause) {
        guard explained?.version != update.version || explained?.cause != cause else { return }
        explained = (update.version, cause)
        notices.show(UpdateCopy.deferralNotice(for: update, cause: cause))
    }
}

/// Only the next build, after contacting its matching daemon, can shorten
/// the update lease. If the app never reopens the daemon expires it itself.
@MainActor
struct UpdateHandoff {
    private static let key = "Retreat.updateHandoff"
    let defaults: UserDefaults
    let build: String

    func record(_ id: UUID) {
        defaults.set(["id": id.uuidString, "build": build], forKey: Self.key)
    }

    func previousReservation(for daemonBuild: String?) -> UUID? {
        guard daemonBuild == build,
              let record = defaults.dictionary(forKey: Self.key) as? [String: String],
              let previous = record["build"], previous != build,
              let raw = record["id"] else { return nil }
        return UUID(uuidString: raw)
    }

    func clear(_ id: UUID) {
        if defaults.dictionary(forKey: Self.key)?["id"] as? String == id.uuidString {
            defaults.removeObject(forKey: Self.key)
        }
    }
}
