import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The idle-window mapping from the daemon's answer to the window's state
/// (ADR 0013, ADR 0014; issue #95).
///
/// Setup history determines whether the user can open the activation flow.
/// A missing or stale verdict must never undo completed setup (issue #95).
@MainActor
struct EnforcementStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func idleStatus(
        enforcement: EnforcementHealthStatus = .healthy,
        readiness: EnforcementReadinessReport
    ) -> DaemonStatus {
        DaemonStatus(
            observedAt: now, commitment: .idle, enforcement: enforcement,
            readiness: readiness, compatibility: DaemonCompatibility()
        )
    }

    private func passedReadiness(validatedAt: Date) -> EnforcementReadinessReport {
        EnforcementReadinessReport(
            filterConfigurationIsEnabled: true, validation: .passed, validatedAt: validatedAt)
    }

    private func failedReadiness(
        _ failure: EnforcementValidationFailure, validatedAt: Date
    ) -> EnforcementReadinessReport {
        EnforcementReadinessReport(
            filterConfigurationIsEnabled: true, validation: .failed(failure),
            validatedAt: validatedAt)
    }

    // MARK: - The healthy paths

    @Test func aFreshPassingVerdictReadsAsIdle() {
        let status = EnforcementStatus.withoutCommitment(
            idleStatus(readiness: passedReadiness(validatedAt: now)), asOf: now)

        #expect(status == .idle)
        #expect(status.canStartCommitment)
    }

    /// Issue #95's regression. A passing verdict older than
    /// ``EnforcementReadinessReport/maximumValidationAge`` refuses *activation*
    /// — beat 4 re-runs the check and refuses stale evidence — but it does not
    /// un-set-up the Mac, and the window must not claim it does.
    @Test func aStalePassingVerdictStillReadsAsIdle() {
        let stale = now.addingTimeInterval(
            -(EnforcementReadinessReport.maximumValidationAge + 1))

        let status = EnforcementStatus.withoutCommitment(
            idleStatus(readiness: passedReadiness(validatedAt: stale)), asOf: now)

        #expect(status == .idle)
    }

    @Test func aFuturePassCannotEstablishCompletionOrUndoAnEarlierPass() {
        let daemon = idleStatus(readiness: passedReadiness(validatedAt: now.addingTimeInterval(3600)))
        #expect(EnforcementStatus.withoutCommitment(daemon, asOf: now) == .setupIncomplete)
        #expect(EnforcementStatus.withoutCommitment(
            daemon, asOf: now, setup: SetupProgress(hasCompletedSetup: true)
        ) == .idle)
        #expect(!daemon.readiness.permitsActivation(asOf: now))
    }

    @Test func theSameMissingVerdictMeansDifferentThingsBeforeAndAfterSetup() {
        for enabled in [false, true] {
            let daemon = idleStatus(readiness: EnforcementReadinessReport(filterConfigurationIsEnabled: enabled))
            #expect(EnforcementStatus.withoutCommitment(daemon, asOf: now) == .setupIncomplete)
            #expect(EnforcementStatus.withoutCommitment(
                daemon, asOf: now, setup: SetupProgress(hasCompletedSetup: true)
            ) == .idle)
            #expect(!daemon.readiness.permitsActivation(asOf: now))
        }
    }

    @Test(arguments: [TimeInterval(0), EnforcementReadinessReport.maximumValidationAge + 1])
    func pathFailuresRefuseActivationWithoutBecomingHealthFailures(age: TimeInterval) {
        for failure: EnforcementValidationFailure in [.inconclusive, .networkUnavailable, .connectionNotDropped] {
            let daemon = idleStatus(readiness: failedReadiness(failure, validatedAt: now.addingTimeInterval(-age)))
            #expect(EnforcementStatus.withoutCommitment(daemon, asOf: now) == .setupIncomplete)
            #expect(EnforcementStatus.withoutCommitment(
                daemon, asOf: now, setup: SetupProgress(hasCompletedSetup: true)
            ) == .idle)
            #expect(!daemon.readiness.permitsActivation(asOf: now))
        }
    }

    @Test func actualComponentProblemsStillBlockStartAfterSetup() {
        let setup = SetupProgress(hasCompletedSetup: true)
        for failure: FilterConfigurationFailure in [.disabled, .permissionDenied, .unavailable] {
            let daemon = idleStatus(readiness: EnforcementReadinessReport(configurationFailure: failure))
            let status = EnforcementStatus.withoutCommitment(daemon, asOf: now, setup: setup)
            #expect(status == .needsAttention(.filterConfiguration(failure)))
            #expect(!status.canStartCommitment)
        }
        let unresolved = idleStatus(readiness: failedReadiness(.filterNotArmed, validatedAt: now))
        #expect(EnforcementStatus.withoutCommitment(unresolved, asOf: now, setup: setup)
            == .needsAttention(.filterUnconfirmed))
        let revoked = idleStatus(readiness: failedReadiness(.extensionNotApproved, validatedAt: now))
        #expect(EnforcementStatus.withoutCommitment(revoked, asOf: now, setup: setup)
            == .needsAttention(.approvals))
    }

    // MARK: - Enforcement health still comes first

    /// The fail-open precedence is unchanged: a Degraded daemon is Degraded no
    /// matter how fresh and passing its readiness report is (ADR 0018,
    /// stories 69–70).
    @Test func degradedEnforcementOutranksEveryReadinessAnswer() {
        for readiness in [
            passedReadiness(validatedAt: now),
            passedReadiness(validatedAt: now.addingTimeInterval(-3600)),
            EnforcementReadinessReport(),
            failedReadiness(.inconclusive, validatedAt: now),
        ] {
            let status = EnforcementStatus.withoutCommitment(
                idleStatus(enforcement: .degraded(.failedOpen), readiness: readiness), asOf: now)

            #expect(status == .enforcementUnverified(.failedOpen))
        }
    }
}
