import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Ticket 0007 replacing ticket 0009's stub: the activation flow's readiness
/// answer now comes from the daemon's real end-to-end enforcement validation.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
@Suite("The activation flow's readiness comes from the real check (ticket 0007)")
struct DaemonEnforcementReadinessCheckerTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func status(
        _ validation: EnforcementValidation?,
        validatedAt: Date?
    ) -> DaemonStatus {
        DaemonStatus(
            observedAt: now,
            commitment: .idle,
            readiness: EnforcementReadinessReport(
                filterConfigurationIsEnabled: true,
                validation: validation,
                validatedAt: validatedAt), compatibility: DaemonCompatibility()
        )
    }

    func checker(_ client: StubCommitmentAuthorityClient) -> DaemonEnforcementReadinessChecker {
        DaemonEnforcementReadinessChecker(authority: client, now: { self.now })
    }

    @Test("A fresh pass is ready")
    func aFreshPassIsReady() async {
        let client = StubCommitmentAuthorityClient(
            currentStatus: status(.passed, validatedAt: now))
        #expect(await checker(client).checkReadiness() == .ready)
    }

    @Test("Every check really asks the daemon rather than remembering")
    func everyCheckAsksTheDaemon() async {
        // The flow re-checks whenever its answer ages out. If this cached, the
        // re-check would return the same stale evidence the freshness rule
        // exists to reject.
        let client = StubCommitmentAuthorityClient(
            currentStatus: status(.passed, validatedAt: now))
        let checker = checker(client)
        _ = await checker.checkReadiness()
        _ = await checker.checkReadiness()
        #expect(client.validationRequests == 2)
    }

    @Test("A daemon that has never validated refuses as unproven")
    func neverValidatedRefuses() async {
        let client = StubCommitmentAuthorityClient(
            currentStatus: status(nil, validatedAt: nil))
        #expect(await checker(client).checkReadiness() == .notReady(.enforcementUnproven))
    }

    @Test("A pass that aged out refuses rather than coasting")
    func aStalePassRefuses() async {
        let stale = now.addingTimeInterval(-(EnforcementReadinessReport.maximumValidationAge + 1))
        let client = StubCommitmentAuthorityClient(
            currentStatus: status(.passed, validatedAt: stale))
        #expect(await checker(client).checkReadiness() == .notReady(.enforcementUnproven))
    }

    @Test("A missing system extension is named as something the user can act on")
    func anUnapprovedExtensionIsNamed() async {
        let client = StubCommitmentAuthorityClient(
            currentStatus: status(.failed(.extensionNotApproved), validatedAt: now))
        #expect(
            await checker(client).checkReadiness()
                == .notReady(.privilegedComponentsNotApproved))
    }

    @Test("A disarmed filter is named as the filter, not as an unproven path")
    func aDisarmedFilterIsNamed() async {
        let client = StubCommitmentAuthorityClient(
            currentStatus: status(.failed(.filterNotArmed), validatedAt: now))
        #expect(await checker(client).checkReadiness() == .notReady(.filterNotResponding))
    }

    @Test("The failures Retreat cannot turn into an action read as unproven")
    func theRestReadAsUnproven() async {
        for failure: EnforcementValidationFailure in [
            .connectionNotDropped, .networkUnavailable, .inconclusive,
        ] {
            let client = StubCommitmentAuthorityClient(
                currentStatus: status(.failed(failure), validatedAt: now))
            #expect(await checker(client).checkReadiness() == .notReady(.enforcementUnproven))
        }
    }

    @Test("An unreachable daemon refuses without pretending to know why")
    func anUnreachableDaemonRefuses() async {
        let client = StubCommitmentAuthorityClient()
        client.validationFailure = .daemonUnavailable(detail: "not installed")
        #expect(await checker(client).checkReadiness() == .notReady(.daemonUnavailable))
    }

    @Test("A daemon that could not be verified is not conflated with an absent one")
    func anUnverifiedDaemonIsItsOwnCause() async {
        let client = StubCommitmentAuthorityClient()
        client.validationFailure = .notAuthorized
        #expect(await checker(client).checkReadiness() == .notReady(.connectionNotAuthorized))
    }

    @Test("Every refusal cause the daemon can produce has copy")
    func everyRefusalHasCopy() {
        // The refusal is a terminal state with one action; a cause with no copy
        // would render an empty explanation at exactly the moment ui-spec §6
        // asks Retreat to name what did not pass.
        for failure in EnforcementValidationFailure.allCases {
            let cause = ActivationRefusalCause(
                validationRefusal: .validationFailed(failure))
            #expect(!ActivationRefusal(cause: cause).causeDetail.isEmpty)
        }
        for refusal: ActivationValidationRefusal in [
            .neverValidated, .validationStale(validatedAt: now),
        ] {
            let cause = ActivationRefusalCause(validationRefusal: refusal)
            #expect(!ActivationRefusal(cause: cause).causeDetail.isEmpty)
        }
    }
}
