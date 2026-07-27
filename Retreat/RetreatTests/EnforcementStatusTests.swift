import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The idle-window mapping from the daemon's answer to the window's state
/// (ADR 0013, ADR 0014; issue #95).
///
/// The setup gate and the Ready state are claims about different things — "this
/// Mac has never proven it can block" versus "this Mac is set up and nothing is
/// running" — and the mapping must not let the mere age of a passing verdict
/// move a Mac from the second claim to the first. Issue #95 observed exactly
/// that: every set-up Mac fell back behind the full setup gate two minutes
/// after each passing test, forever.
@MainActor
struct EnforcementStatusTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func idleStatus(
        enforcement: EnforcementHealthStatus = .healthy,
        readiness: EnforcementReadinessReport
    ) -> DaemonStatus {
        DaemonStatus(observedAt: now, commitment: .idle, enforcement: enforcement, readiness: readiness)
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

    @Test func aFreshPassingVerdictReadsAsReady() {
        let status = EnforcementStatus.withoutCommitment(
            idleStatus(readiness: passedReadiness(validatedAt: now)), asOf: now)

        #expect(status == .idle)
        #expect(status.canStartCommitment)
    }

    /// Issue #95's regression. A passing verdict older than
    /// ``EnforcementReadinessReport/maximumValidationAge`` refuses *activation*
    /// — beat 4 re-runs the check and refuses stale evidence — but it does not
    /// un-set-up the Mac, and the window must not claim it does.
    @Test func aStalePassingVerdictStillReadsAsReady() {
        let stale = now.addingTimeInterval(
            -(EnforcementReadinessReport.maximumValidationAge + 1))

        let status = EnforcementStatus.withoutCommitment(
            idleStatus(readiness: passedReadiness(validatedAt: stale)), asOf: now)

        #expect(status == .idle)
    }

    /// A verdict stamped in the future is not fresh either
    /// (``EnforcementReadinessReport/isFresh(asOf:)`` measures both
    /// directions), and the mapping stays honest about what that means: the
    /// check did pass on this Mac, so it is a set-up Mac with unusable
    /// evidence — Ready, with activation regenerating the proof — never a Mac
    /// that skipped setup.
    @Test func aFutureStampedPassingVerdictReadsAsReadyNotUnfinishedSetup() {
        let future = now.addingTimeInterval(3600)

        let status = EnforcementStatus.withoutCommitment(
            idleStatus(readiness: passedReadiness(validatedAt: future)), asOf: now)

        #expect(status == .idle)
    }

    // MARK: - The gate's one true condition

    @Test func aDaemonThatHasNeverValidatedReadsAsSetupIncomplete() {
        let status = EnforcementStatus.withoutCommitment(
            idleStatus(readiness: EnforcementReadinessReport()), asOf: now)

        #expect(status == .setupIncomplete)
    }

    // MARK: - A failed check is neither

    /// A failed verdict with healthy enforcement is reachable — the XPC
    /// validation files its verdict in the readiness report without reporting a
    /// fault to the health coordinator — and both easy mappings would lie:
    /// Ready claims protection the last check disproved, and the setup gate
    /// tells a person who finished setup that they did not.
    @Test(arguments: [TimeInterval(0), EnforcementReadinessReport.maximumValidationAge + 1])
    func aFailedVerdictIsNeitherReadyNorUnfinishedSetup(age: TimeInterval) {
        let status = EnforcementStatus.withoutCommitment(
            idleStatus(
                readiness: failedReadiness(
                    .networkUnavailable, validatedAt: now.addingTimeInterval(-age))),
            asOf: now)

        #expect(status == .enforcementUnverified(.pathUnverified))
        #expect(status != .idle)
        #expect(status != .setupIncomplete)
        #expect(status.canStartCommitment == false)
    }

    /// The failure-to-reason table mirrors the validator's own
    /// (`EnforcementValidator.degradedReason(for:)`): a filter that is not on
    /// the path at all is fail-open, everything else is an unverified path.
    @Test func aFailedVerdictCarriesTheValidatorsReason() {
        let expected: [EnforcementValidationFailure: DegradedReason] = [
            .extensionNotApproved: .failedOpen,
            .filterNotArmed: .failedOpen,
            .connectionNotDropped: .pathUnverified,
            .networkUnavailable: .pathUnverified,
            .inconclusive: .pathUnverified,
        ]

        for failure in EnforcementValidationFailure.allCases {
            let status = EnforcementStatus.withoutCommitment(
                idleStatus(readiness: failedReadiness(failure, validatedAt: now)), asOf: now)

            #expect(status == .enforcementUnverified(expected[failure]!))
        }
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
