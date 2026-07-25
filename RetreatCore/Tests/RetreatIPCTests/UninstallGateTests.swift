import Foundation
import RetreatCore
import Testing

@testable import RetreatIPC

/// ADR 0001 and story 61: the supported uninstall refuses to remove enforcement
/// components while a Commitment is active, and says when removal becomes
/// available.
@Suite("Uninstall is refused while a Commitment is running (ADR 0001)")
struct UninstallGateTests {
    static func active(
        endsAt: Date,
        health: CommitmentHealth = .healthy
    ) -> DaemonStatus {
        DaemonStatus(
            observedAt: .now,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: .now,
                    scopeGeneration: 1,
                    scope: [Domain("reddit.com")!],
                    remainingDuration: 3600,
                    projectedEndTime: ProjectedEndTime(date: endsAt),
                    latestPermittedEndTime: endsAt.addingTimeInterval(3600),
                    health: health
                )
            )
        )
    }

    @Test("An active Commitment refuses removal and carries its End Time")
    func activeCommitmentRefuses() {
        let endsAt = Date.now.addingTimeInterval(90 * 60)

        let ruling = UninstallGate.ruling(for: Self.active(endsAt: endsAt))

        #expect(ruling == .refused(.commitmentActive(endsAt: ProjectedEndTime(date: endsAt))))
    }

    /// A Degraded Commitment is still a Commitment being retried until its End
    /// Time (ADR 0018). If Degraded permitted removal, "make Retreat unable to
    /// verify itself" would be a two-step bypass.
    @Test("A Degraded Commitment refuses removal too")
    func degradedCommitmentRefuses() {
        let endsAt = Date.now.addingTimeInterval(30 * 60)

        let ruling = UninstallGate.ruling(for: Self.active(endsAt: endsAt, health: .degraded))

        #expect(ruling.isRefused)
    }

    @Test("Idle permits removal")
    func idlePermits() {
        let status = DaemonStatus(observedAt: .now, commitment: .idle)

        #expect(UninstallGate.ruling(for: status) == .mayUninstall)
    }

    @Test("A Commitment that has ended permits removal")
    func expiredPermits() {
        let status = DaemonStatus(observedAt: .now, commitment: .expired(endedAt: .now))

        #expect(UninstallGate.ruling(for: status) == .mayUninstall)
    }

    /// The direction that matters: no answer is not "no Commitment".
    @Test("No answer from the daemon refuses removal")
    func unknownStateRefuses() {
        #expect(UninstallGate.ruling(for: nil) == .refused(.enforcementStateUnknown))
    }
}
