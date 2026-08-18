import Foundation
import RetreatCore
import RetreatFiltering
import Testing

@testable import RetreatAuthority

// MARK: - Doubles

/// A connection layer that answers from a script instead of the network.
///
/// The whole point of the seam: CI has no network guarantees, and a check whose
/// verdicts could only be established by really reaching
/// `blocktest.retreat.computer` would be a check nobody could regression-test.
final class ScriptedConnector: DiagnosticConnecting, @unchecked Sendable {
    private let lock = NSLock()
    private var answers: [Domain: DiagnosticConnectionOutcome]
    private let onProbe: (@Sendable () -> Void)?
    private(set) var probed: [Domain] = []

    init(
        _ answers: [Domain: DiagnosticConnectionOutcome] = [:],
        onProbe: (@Sendable () -> Void)? = nil
    ) {
        self.answers = answers
        self.onProbe = onProbe
    }

    func connect(to domain: Domain, timeout: TimeInterval) async -> DiagnosticConnectionOutcome {
        onProbe?()
        return lock.withLock {
            probed.append(domain)
            return answers[domain] ?? .connectionFailed
        }
    }
}

/// What the daemon can see of the filter without touching the network.
struct StubFilterPath: FilterPathReporting {
    var readiness: FilterPathReadiness

    init(extensionIsApproved: Bool = true, filterConfigurationIsEnabled: Bool = true) {
        readiness = FilterPathReadiness(
            extensionIsApproved: extensionIsApproved,
            filterConfigurationIsEnabled: filterConfigurationIsEnabled
        )
    }

    func filterPathReadiness() async -> FilterPathReadiness { readiness }
}

/// Records what the validator asked the provider to enforce, and for how long.
final class RecordingLender: ValidationProbeLending, @unchecked Sendable {
    private let lock = NSLock()
    let refusesToLend: Bool
    private(set) var lent: [ValidationProbe] = []
    private(set) var withdrawals = 0

    init(refusesToLend: Bool = false) {
        self.refusesToLend = refusesToLend
    }

    var isLent: Bool { lock.withLock { lent.count > withdrawals } }

    func lendValidationProbe(_ probe: ValidationProbe) async -> Bool {
        guard !refusesToLend else { return false }
        lock.withLock { lent.append(probe) }
        return true
    }

    func withdrawValidationProbe() async {
        lock.withLock { withdrawals += 1 }
    }
}

/// Collects the verdicts a validator pushes into the authority.
final class RecordingValidationSink: ValidationRecording, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var recorded: [(EnforcementValidation, Date)] = []

    func recordValidation(
        _ validation: EnforcementValidation,
        at instant: Date
    ) async {
        lock.withLock { recorded.append((validation, instant)) }
    }
}

// MARK: - Tests

@Suite("The end-to-end enforcement validation (ticket 0007)")
struct EnforcementValidatorTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    let domains = ValidationDomains.blocktest

    func validator(
        connector: ScriptedConnector,
        path: StubFilterPath = StubFilterPath(),
        lender: RecordingLender = RecordingLender(),
        sink: RecordingValidationSink? = nil
    ) -> EnforcementValidator {
        EnforcementValidator(
            lender: lender,
            path: path,
            connector: connector,
            domains: domains,
            recorder: sink,
            clock: { self.now }
        )
    }

    // MARK: Pre-flight — nothing is put on the wire before the filter can work

    @Test("An unapproved system extension is named, and nothing is probed")
    func unapprovedExtensionIsNamed() async {
        let connector = ScriptedConnector()
        let lender = RecordingLender()
        let subject = validator(
            connector: connector,
            path: StubFilterPath(extensionIsApproved: false),
            lender: lender
        )

        #expect(await subject.validate() == .failed(.extensionNotApproved))
        // No network, and nothing lent: a filter that cannot run is a cause
        // Retreat can state without asking the internet about it (ADR 0017).
        #expect(connector.probed.isEmpty)
        #expect(lender.lent.isEmpty)
    }

    @Test("A filter that would not come up is named, and nothing is probed")
    func aFilterThatWouldNotArmIsNamed() async {
        // `filterNotArmed` means Retreat *asked* for the filter and it did not
        // come up — lending arms it, so a merely-idle filter is not this case.
        // The probe is taken back rather than left lent on the way out.
        let connector = ScriptedConnector()
        let lender = RecordingLender()
        let subject = validator(
            connector: connector,
            path: StubFilterPath(filterConfigurationIsEnabled: false),
            lender: lender
        )

        #expect(await subject.validate() == .failed(.filterNotArmed))
        #expect(connector.probed.isEmpty)
        #expect(lender.lent.count == 1)
        #expect(!lender.isLent)
    }

    // MARK: The verdict table

    @Test("The probed domain failing while its sibling answers is the pass")
    func theProbedDomainFailingWhileTheSiblingAnswersPasses() async {
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        #expect(await validator(connector: connector).validate() == .passed)
    }

    @Test("The probed domain answering is the filter not dropping it")
    func theProbedDomainAnsweringIsAFailure() async {
        let connector = ScriptedConnector([
            domains.probed: .answered,
            domains.control: .answered,
        ])
        #expect(await validator(connector: connector).validate() == .failed(.connectionNotDropped))
    }

    @Test("Both failing is a network Retreat cannot see through, not a proven filter")
    func bothFailingIsNetworkUnavailable() async {
        // The distinction this whole design exists for. Without the control
        // connection, "nothing got through" would look identical to "the filter
        // works", and Retreat would claim proof from a pulled Ethernet cable.
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .connectionFailed,
        ])
        #expect(await validator(connector: connector).validate() == .failed(.networkUnavailable))
    }

    @Test("Something answering in the controlled host's place proves nothing")
    func anInterceptedControlIsInconclusive() async {
        // A captive portal or interception proxy answering 200 for the control
        // host would otherwise read as "the network is fine", turning an
        // intercepted probe into a pass.
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answeredByAnotherHost,
        ])
        #expect(await validator(connector: connector).validate() == .failed(.inconclusive))
    }

    @Test("An intercepted probe is inconclusive, not a filter failure")
    func anInterceptedProbeIsInconclusive() async {
        let connector = ScriptedConnector([
            domains.probed: .answeredByAnotherHost,
            domains.control: .answered,
        ])
        #expect(await validator(connector: connector).validate() == .failed(.inconclusive))
    }

    @Test("A probe that could not be lent is inconclusive, never a pass")
    func anUnlendableEntryIsInconclusive() async {
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        let subject = validator(connector: connector, lender: RecordingLender(refusesToLend: true))

        #expect(await subject.validate() == .failed(.inconclusive))
        // Nothing was probed, because a probe against a probe that never
        // reached the provider would "pass" for any host that happens to be
        // unreachable.
        #expect(connector.probed.isEmpty)
    }

    // MARK: The ephemeral validation probe

    @Test("The probe is withdrawn on every path, including the failing ones")
    func theEntryIsAlwaysWithdrawn() async {
        for outcome in [
            DiagnosticConnectionOutcome.answered, .answeredByAnotherHost, .connectionFailed,
        ] {
            let lender = RecordingLender()
            let connector = ScriptedConnector([domains.probed: outcome, domains.control: outcome])
            _ = await validator(connector: connector, lender: lender).validate()
            #expect(lender.lent.count == 1)
            #expect(lender.withdrawals == 1)
            #expect(!lender.isLent)
        }
    }

    @Test("The probe names the controlled domain and expires on its own")
    func theEntryIsBoundedAndControlled() async throws {
        let lender = RecordingLender()
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        _ = await validator(connector: connector, lender: lender).validate()

        let probe = try #require(lender.lent.first)
        #expect(probe.domain == domains.probed)
        #expect(probe.expiresAt <= now.addingTimeInterval(ValidationProbe.maximumDuration))
        #expect(probe.expiresAt > now)
    }

    @Test("The probe is in force while the connections are actually attempted")
    func theEntryIsLiveDuringTheProbe() async {
        // The ordering property the whole check rests on. Lending after the
        // connection, or withdrawing before it, would make every run a probe
        // against an unenforced hostname — and a "pass" from that says nothing
        // about the filter at all.
        let lender = RecordingLender()
        nonisolated(unsafe) var lentDuringProbe: [Bool] = []
        let connector = ScriptedConnector(
            [domains.probed: .connectionFailed, domains.control: .answered],
            onProbe: { lentDuringProbe.append(lender.isLent) }
        )
        _ = await validator(connector: connector, lender: lender).validate()

        #expect(lentDuringProbe == [true, true])
    }

    @Test("The control domain is never lent, so a pass needs a live network")
    func theControlDomainIsNeverEnforced() async {
        let lender = RecordingLender()
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        _ = await validator(connector: connector, lender: lender).validate()

        #expect(!lender.lent.contains { $0.domain == domains.control })
    }

    @Test("Both controlled hostnames are probed, and nothing else is")
    func onlyTheControlledHostnamesAreProbed() async {
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        _ = await validator(connector: connector).validate()
        #expect(Set(connector.probed) == [domains.probed, domains.control])
    }

    // MARK: Recording

    @Test("Every verdict is recorded with the instant it was established")
    func everyVerdictIsRecorded() async throws {
        let sink = RecordingValidationSink()
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        _ = await validator(connector: connector, sink: sink).validate()

        let recorded = try #require(sink.recorded.first)
        #expect(recorded.0 == .passed)
        #expect(recorded.1 == now)
    }

    @Test("A failing verdict is recorded too — silence would look like freshness")
    func failingVerdictsAreRecorded() async throws {
        let sink = RecordingValidationSink()
        let connector = ScriptedConnector([domains.probed: .answered, domains.control: .answered])
        _ = await validator(connector: connector, sink: sink).validate()

        #expect(sink.recorded.map(\.0) == [.failed(.connectionNotDropped)])
    }

    // MARK: Ticket 0006's seam

    @Test("A pass is the verified verdict the health machine needs")
    func aPassVerifiesEnforcement() async {
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .answered,
        ])
        #expect(await validator(connector: connector).verifyEnforcement(of: nil) == .verified)
    }

    @Test("Losing the diagnostic service degrades health and nothing else")
    func aLostDiagnosticServiceOnlyAffectsHealth() async {
        // ADR 0017: validation needs the network, but *loss* of the diagnostic
        // service during a Commitment must never weaken enforcement. The
        // strongest statement this seam can make about that is the one it
        // returns: an unverified verdict, which ADR 0018 turns into Degraded —
        // a state that keeps enforcing and keeps retrying.
        let connector = ScriptedConnector([
            domains.probed: .connectionFailed,
            domains.control: .connectionFailed,
        ])
        let scope = Scope(generation: 2, domains: [Domain("reddit.com")!])
        #expect(
            await validator(connector: connector).verifyEnforcement(of: scope)
                == .unverified(.pathUnverified))
    }

    @Test("A filter that is not there at all fails open rather than merely unverified")
    func anAbsentFilterFailsOpen() async {
        let connector = ScriptedConnector()
        let subject = validator(connector: connector, path: StubFilterPath(extensionIsApproved: false))
        #expect(await subject.verifyEnforcement(of: nil) == .unverified(.failedOpen))
    }

    @Test("A filter that did not drop the domain is not verified")
    func aFilterThatDidNotDropIsNotVerified() async {
        let connector = ScriptedConnector([domains.probed: .answered, domains.control: .answered])
        #expect(
            await validator(connector: connector).verifyEnforcement(of: nil)
                == .unverified(.pathUnverified))
    }

    // MARK: The controlled domains

    @Test("The controlled domains are the project's own, and are siblings")
    func theControlledDomainsAreTheProjectsOwn() throws {
        let controlled = ValidationDomains.blocktest
        #expect(controlled.probed.name == "old.blocktest.retreat.computer")
        #expect(controlled.control.name == "new.blocktest.retreat.computer")

        // Siblings under one apex on purpose: they are the same origin on the
        // same shared anycast addresses, so the *only* variable between the two
        // connections is the hostname the filter attributed the flow to. No
        // assertion anywhere treats those addresses as unique to Retreat.
        let apex = try #require(Domain("blocktest.retreat.computer"))
        #expect(controlled.probed.isWithin(apex))
        #expect(controlled.control.isWithin(apex))

        // Neither contains the other, so lending the probed entry cannot make
        // the control unreachable and quietly turn every run inconclusive.
        #expect(!controlled.probed.isWithin(controlled.control))
        #expect(!controlled.control.isWithin(controlled.probed))
    }
}
