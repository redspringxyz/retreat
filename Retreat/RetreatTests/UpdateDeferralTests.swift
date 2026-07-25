import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// ADR 0016's rule, on its own: an update may be discovered, downloaded and
/// staged whenever, and may replace nothing while a Commitment is running.
///
/// The rule is a pure function of the daemon's status so that it can be asked
/// on the line before the only call in Retreat that can replace a component —
/// see ``UpdateControllerTests``, which exercises that funnel.
@MainActor
struct UpdateDeferralTests {
    private let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - The rule

    @Test("An active Commitment defers installation, and says until when")
    func anActiveCommitmentDefersInstallation() throws {
        let status = SampleCollection.activeStatus(remaining: 90 * 60, observedAt: now)
        guard case .active(let active) = status.commitment else {
            Issue.record("the sample is an active Commitment")
            return
        }

        let ruling = UpdateInstallationGate.ruling(for: status)

        #expect(ruling == .deferred(.commitmentActive(endsAt: active.projectedEndTime)))
    }

    /// The other half of ADR 0016: deferral ends with the Commitment. Nothing
    /// else has to happen — no restart, no user action — for the staged update
    /// to become installable.
    @Test("An expired Commitment lets the staged update install")
    func anExpiredCommitmentLetsTheUpdateInstall() {
        let status = DaemonStatus(observedAt: now, commitment: .expired(endedAt: now))

        #expect(UpdateInstallationGate.ruling(for: status) == .mayInstall)
    }

    @Test("An idle Mac lets the staged update install")
    func anIdleMacLetsTheUpdateInstall() {
        let status = DaemonStatus(observedAt: now, commitment: .idle)

        #expect(UpdateInstallationGate.ruling(for: status) == .mayInstall)
    }

    /// The gate asks one question — is a Commitment running? — and Degraded is
    /// not an answer to it. With no Commitment there is nothing an installation
    /// could open a gap in, and refusing here would leave a Mac that cannot
    /// verify enforcement stuck on the version that cannot verify it.
    @Test("Unverified enforcement with no Commitment does not defer")
    func unverifiedEnforcementWithNoCommitmentDoesNotDefer() {
        let status = SampleCollection.unverifiedStatus(observedAt: now)

        #expect(UpdateInstallationGate.ruling(for: status) == .mayInstall)
    }

    /// A Degraded Commitment is still a Commitment. Retreat is retrying until
    /// the End Time (ADR 0018), and swapping the components out from under
    /// those retries is the one thing ADR 0016 forbids.
    @Test("A Degraded Commitment defers like any other")
    func aDegradedCommitmentDefersLikeAnyOther() {
        let status = SampleCollection.activeStatus(health: .degraded, observedAt: now)

        #expect(UpdateInstallationGate.ruling(for: status) != .mayInstall)
    }

    /// The fail-safe direction, and the reason the gate takes an optional: a
    /// daemon that cannot be reached has not said there is no Commitment. It
    /// has said nothing, and Retreat never installs into an enforcement state
    /// it cannot see.
    @Test("No answer from the daemon defers")
    func noAnswerFromTheDaemonDefers() {
        #expect(UpdateInstallationGate.ruling(for: nil) == .deferred(.enforcementStateUnknown))
    }
}
