import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// ADR 0011, applied to the one component in Retreat that deliberately makes
/// network connector: a validation probe must not persist what it probed
/// beyond counters and verdicts.
///
/// The check runs on every material network-path change and on every recovery
/// retry for as long as a Commitment lasts. A record that accumulated a line
/// per run would be a log of when this Mac changed networks — not browsing, but
/// exactly the kind of activity dataset ADR 0011 rules out.
@Suite("The validation probe records nothing about what it probed")
struct ValidationPrivacyTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("The readiness that crosses to the UI names no host")
    func readinessNamesNoHost() throws {
        for validation: EnforcementValidation in [.passed]
            + EnforcementValidationFailure.allCases.map(EnforcementValidation.failed)
        {
            let report = EnforcementReadinessReport(
                filterConfigurationIsEnabled: true, validation: validation, validatedAt: now)
            let rendered = String(decoding: try DaemonWireCoding.encode(report), as: UTF8.self)
            for secret in ["blocktest", "redspring", "old.", "new."] {
                #expect(!rendered.contains(secret), "readiness leaked \(secret)")
            }
        }
    }

    @Test("The verdict is a reason code, never a transcript")
    func theVerdictIsAReasonCode() {
        // Every failure is one of five named causes and carries no free text,
        // no URL, no address, and no timing detail. Naming the cause is what
        // ui-spec §6 asks for; anything more would be a record of the probe.
        for failure in EnforcementValidationFailure.allCases {
            #expect(!failure.rawValue.contains("."))
            #expect(!failure.rawValue.contains("blocktest"))
        }
    }

    @Test("Running the check many times accumulates nothing")
    func repeatedChecksAccumulateNothing() async {
        // The recovery loop runs this every five seconds at first. The only
        // thing that may change between runs is the verdict and its instant.
        let lender = RecordingLender()
        let connector = ScriptedConnector([
            ValidationDomains.blocktest.probed: .connectionRejected,
            ValidationDomains.blocktest.control: .answered,
        ])
        let authority = CommitmentAuthority(clock: { self.now })
        let validator = EnforcementValidator(
            lender: lender,
            path: StubFilterPath(),
            connector: connector,
            recorder: authority,
            clock: { self.now }
        )

        for _ in 0..<10 { _ = await validator.validate() }

        let readiness = await authority.status().readiness
        #expect(readiness.validation == .passed)
        #expect(readiness.validatedAt == now)
        // One current answer, not ten remembered ones.
        #expect(lender.withdrawals == 10)
    }

    @Test("A withdrawn entry leaves no trace in the published directive")
    func aWithdrawnEntryLeavesNoTrace() async throws {
        let authority = CommitmentAuthority(clock: { self.now })
        let directives = InMemoryEnforcementDirectiveStore()
        let coordinator = FilterArmingCoordinator(
            authority: authority,
            configuration: RecordingFilterConfiguration(),
            directives: directives,
            clock: { self.now }
        )
        await coordinator.start()

        _ = await coordinator.lendValidationProbe(
            ValidationProbe(domain: ValidationDomains.blocktest.probed, lentAt: now))
        await coordinator.withdrawValidationProbe()

        let directive = try #require(try directives.load())
        let rendered = String(decoding: try JSONEncoder().encode(directive), as: UTF8.self)
        #expect(!rendered.contains("blocktest"))
    }
}
