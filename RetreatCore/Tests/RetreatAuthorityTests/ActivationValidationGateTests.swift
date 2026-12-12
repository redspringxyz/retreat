import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// Story 26 and 28, on the wire: the daemon itself refuses to start a
/// Commitment it has not recently proven it can enforce.
///
/// The activation flow refuses first (ticket 0009), which is where the user
/// sees an explanation. This is the layer behind it: a client that skipped the
/// check, or was built without one, still cannot get a Commitment started.
/// A daemon service over an anonymous listener, with the whole composition kept
/// alive for the length of a test.
final class ValidationGateHarness {
    let authority: CommitmentAuthority
    let service: DaemonXPCService
    let listener: NSXPCListener
    let client: XPCCommitmentAuthorityClient

    init(
        clock: @escaping @Sendable () -> Date,
        durableState: DurableCommitmentStore = .inMemory(),
        validator: (any EnforcementValidating)? = nil
    ) {
        authority = CommitmentAuthority(durableState: durableState, clock: clock)
        service = DaemonXPCService(
            authority: authority,
            codeSigningRequirement: nil,
            validator: validator
        )
        listener = NSXPCListener.anonymous()
        listener.delegate = service
        listener.resume()
        client = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(listener.endpoint),
            codeSigningRequirement: nil
        )
    }

    func tearDown() {
        client.close()
        listener.invalidate()
    }
}

@Suite("The daemon refuses activation without proven enforcement (story 26)", .serialized)
struct ActivationValidationGateTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func request(_ names: String...) throws -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: try names.map { Website(domain: try #require(Domain($0))) },
            duration: try #require(CommitmentDuration.hours(2))
        )
    }

    func harness(validator: (any EnforcementValidating)? = nil) -> ValidationGateHarness {
        ValidationGateHarness(clock: { self.now }, validator: validator)
    }

    @Test("A daemon that has never validated refuses, and starts nothing")
    func neverValidatedRefuses() async throws {
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client

        await #expect(throws: DaemonError.enforcementNotValidated(.neverValidated)) {
            try await client.activate(try request("reddit.com"))
        }
        // Nothing started: the refusal is refusal, not a slower activation.
        #expect(await !authority.status().isActive)
    }

    @Test("A fresh passing validation lets activation through")
    func aFreshPassLetsActivationThrough() async throws {
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: now)

        let status = try await client.activate(try request("reddit.com"))
        #expect(status.isActive)
    }

    @Test("A failed validation refuses with the cause it established")
    func aFailedValidationRefusesWithItsCause() async throws {
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client
        await authority.recordValidation(.failed(.connectionNotDropped), at: now)

        await #expect(
            throws: DaemonError.enforcementNotValidated(.validationFailed(.connectionNotDropped))
        ) {
            try await client.activate(try request("reddit.com"))
        }
    }

    @Test("A validation that has aged out refuses as stale")
    func aStaleValidationRefuses() async throws {
        let staleness = EnforcementReadinessReport.maximumValidationAge + 1
        let validatedAt = now.addingTimeInterval(-staleness)
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: validatedAt)

        await #expect(
            throws: DaemonError.enforcementNotValidated(.validationStale(validatedAt: validatedAt))
        ) {
            try await client.activate(try request("reddit.com"))
        }
    }

    @Test("Strengthening an active Commitment is never gated on a fresh check")
    func strengtheningIsNotGated() async throws {
        // The one-way rule outranks the check. Making a running Commitment
        // stricter cannot be refused because a diagnostic host went away —
        // that would turn a network outage into a reason a user cannot add a
        // Website (ADR 0004, ADR 0017).
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: now)
        _ = try await client.activate(try request("reddit.com"))

        await authority.recordValidation(.failed(.networkUnavailable), at: now)

        let status = try await client.strengthen(
            .websites([try #require(Domain("youtube.com"))]))
        guard case .active(let active) = status.commitment else {
            Issue.record("Expected an active Commitment")
            return
        }
        #expect(active.scope.count == 2)
    }

    @Test("Extending is never gated on a fresh check either")
    func extendingIsNotGated() async throws {
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: now)
        let started = try await client.activate(try request("reddit.com"))
        guard case .active(let active) = started.commitment else {
            Issue.record("Expected an active Commitment")
            return
        }

        await authority.recordValidation(.failed(.networkUnavailable), at: now)

        let status = try await client.extend(
            to: ProjectedEndTime(date: active.projectedEndTime.date.addingTimeInterval(3600)))
        #expect(status.isActive)
    }

    @Test("The readiness the daemon reports is the readiness it gates on")
    func statusReportsTheSameReadinessItGatesOn() async throws {
        let harness = harness()
        defer { harness.tearDown() }
        let authority = harness.authority
        let client = harness.client
        await authority.recordValidation(.failed(.filterNotArmed), at: now)
        await authority.recordFilterConfigurationIsEnabled(false)

        let status = try await client.status()
        #expect(status.readiness.validation == .failed(.filterNotArmed))
        #expect(status.readiness.validatedAt == now)
        #expect(!status.readiness.filterConfigurationIsEnabled)
        #expect(!status.readiness.permitsActivation(asOf: now))
    }

    @Test("Repeating an unchanged enabled state preserves the last verdict")
    func armingIsReportedIndependently() async {
        let authority = CommitmentAuthority(clock: { self.now })
        await authority.recordFilterConfigurationIsEnabled(true)
        await authority.recordValidation(.passed, at: now)
        await authority.recordFilterConfigurationIsEnabled(true)

        let readiness = await authority.status().readiness
        #expect(readiness.filterConfigurationIsEnabled)
        #expect(readiness.validation == .passed)
        #expect(readiness.validatedAt == now)
    }

    @Test("Validation state never survives a restart")
    func validationIsNotDurable() async throws {
        // A claim about right now that survived a restart would be the same lie
        // ADR 0018 keeps health out of the durable record to prevent. The
        // daemon re-establishes it by running the check.
        let store = DurableCommitmentStore.inMemory()
        let first = CommitmentAuthority(durableState: store, clock: { self.now })
        await first.recordFilterConfigurationIsEnabled(true)
        await first.recordValidation(.passed, at: now)
        _ = try await first.activate(try request("reddit.com"))

        let restarted = CommitmentAuthority(durableState: store, clock: { self.now })
        #expect(await restarted.status().readiness.activationRefusal(asOf: now) == .neverValidated)
    }
}

/// The `validateEnforcement()` request onboarding and its retry use (ticket
/// 0007, scope item 4).
@Suite("Running the validation over XPC", .serialized)
struct ValidateEnforcementXPCTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A validator that answers from a script and files the verdict the way the
    /// real one does.
    final class ScriptedValidator: EnforcementValidating, @unchecked Sendable {
        private let lock = NSLock()
        let validation: EnforcementValidation
        private(set) var runs = 0
        private let at: Date

        /// Wired after the harness exists, because the real validator files its
        /// verdict into the very authority the service was built around.
        var recorder: (any ValidationRecording)?

        init(_ validation: EnforcementValidation, at: Date) {
            self.validation = validation
            self.at = at
        }

        func validate() async -> EnforcementValidation {
            lock.withLock { runs += 1 }
            if let recorder {
                _ = await recorder.recordValidation(validation, at: at, ifCurrent: recorder.validationEpoch)
            }
            return validation
        }
    }

    /// A harness whose service is wired to a scripted validator that records
    /// into the harness's own authority.
    func harness(_ validation: EnforcementValidation) -> (ValidationGateHarness, ScriptedValidator)
    {
        let validator = ScriptedValidator(validation, at: now)
        let harness = ValidationGateHarness(clock: { self.now }, validator: validator)
        validator.recorder = harness.authority
        return (harness, validator)
    }

    @Test("Validating over XPC runs the check and returns the new readiness")
    func validatingRunsTheCheck() async throws {
        let (harness, validator) = harness(.passed)
        defer { harness.tearDown() }

        await harness.authority.recordFilterConfigurationIsEnabled(true)
        let status = try await harness.client.validateEnforcement()
        #expect(validator.runs == 1)
        #expect(status.readiness.validation == .passed)
        #expect(status.readiness.permitsActivation(asOf: now))
    }

    @Test("A failing check answers with the failure rather than throwing")
    func aFailingCheckAnswersWithTheFailure() async throws {
        // Onboarding's step 3 renders running / success / failure and offers
        // retry, never skip (ui-spec §6). A thrown transport-shaped error would
        // make "the check failed" indistinguishable from "the daemon is gone".
        let (harness, _) = harness(.failed(.extensionNotApproved))
        defer { harness.tearDown() }

        let status = try await harness.client.validateEnforcement()
        #expect(status.readiness.validation == .failed(.extensionNotApproved))
    }

    @Test("A failed check leaves activation refused with the cause it named")
    func aFailedCheckRefusesActivation() async throws {
        let (harness, _) = harness(.failed(.connectionNotDropped))
        defer { harness.tearDown() }

        _ = try await harness.client.validateEnforcement()

        await #expect(
            throws: DaemonError.enforcementNotValidated(.validationFailed(.connectionNotDropped))
        ) {
            try await harness.client.activate(
                ActivationRequest(
                    selection: .allWebsites,
                    collectionSnapshot: [Website(domain: Domain("reddit.com")!)],
                    duration: CommitmentDuration.hours(2)!
                )
            )
        }
    }

    @Test("A daemon with no validator wired says so rather than claiming a pass")
    func aDaemonWithoutAValidatorRefuses() async {
        let harness = ValidationGateHarness(clock: { self.now })
        defer { harness.tearDown() }

        await #expect(throws: DaemonError.self) {
            try await harness.client.validateEnforcement()
        }
        #expect(await harness.authority.status().readiness.validation == nil)
    }
}
