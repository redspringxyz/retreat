import Foundation
import RetreatCore
import Testing

@testable import RetreatIPC

/// The rule behind story 26: a Commitment cannot start unless Retreat proved,
/// recently, that it can enforce one.
///
/// Kept as a value with no collaborators so the rule itself is provable. The
/// daemon reads it, the app reads it, and neither gets to have its own opinion
/// about what "fresh" means.
@Suite("Enforcement readiness and the activation gate (ADR 0014, story 26)")
struct EnforcementReadinessReportTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("A daemon that has never validated refuses activation")
    func neverValidatedRefuses() {
        let report = EnforcementReadinessReport()
        #expect(!report.permitsActivation(asOf: now))
        #expect(report.activationRefusal(asOf: now) == .neverValidated)
    }

    @Test("A fresh pass permits activation")
    func aFreshPassPermits() {
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: true, validation: .passed, validatedAt: now)
        #expect(report.permitsActivation(asOf: now))
        #expect(report.activationRefusal(asOf: now) == nil)
    }

    @Test("A pass that has aged out stops permitting activation")
    func aStalePassRefuses() {
        let validatedAt = now
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: true, validation: .passed, validatedAt: validatedAt)
        let later = now.addingTimeInterval(EnforcementReadinessReport.maximumValidationAge + 1)

        #expect(!report.permitsActivation(asOf: later))
        #expect(report.activationRefusal(asOf: later) == .validationStale(validatedAt: validatedAt))
    }

    @Test("A pass timestamped in the future is not fresh either")
    func aFutureStampIsNotFresh() {
        // A clock change between the check and the confirm must not be able to
        // make an old answer look current. The interval is measured in both
        // directions for the same reason ticket 0009's `ReadinessResult` does.
        let validatedAt = now.addingTimeInterval(600)
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: true, validation: .passed, validatedAt: validatedAt)
        #expect(!report.permitsActivation(asOf: now))
    }

    @Test("A failure is named, not merely reported as unproven")
    func aFailureIsNamed() {
        for failure in EnforcementValidationFailure.allCases {
            let report = EnforcementReadinessReport(
                filterConfigurationIsEnabled: false, validation: .failed(failure), validatedAt: now)
            #expect(!report.permitsActivation(asOf: now))
            #expect(report.activationRefusal(asOf: now) == .validationFailed(failure))
        }
    }

    @Test("A stale failure reports the failure, not the staleness")
    func aStaleFailureStillNamesTheFailure() {
        // The user needs the cause. "Your check is old" would replace a real
        // explanation with a procedural one at exactly the moment ui-spec §6
        // asks Retreat to name the likely cause.
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: false,
            validation: .failed(.extensionNotApproved),
            validatedAt: now
        )
        let later = now.addingTimeInterval(EnforcementReadinessReport.maximumValidationAge + 1)
        #expect(report.activationRefusal(asOf: later) == .validationFailed(.extensionNotApproved))
    }

    @Test("Freshness matches the window the activation flow re-checks on")
    func freshnessMatchesTheFlow() {
        // Ticket 0009's preview re-checks every two minutes. If the daemon's
        // window were narrower, a confirm the flow believed was permitted would
        // be refused by the daemon for reasons the user never saw.
        #expect(EnforcementReadinessReport.maximumValidationAge == 120)
    }

    @Test("The report survives the wire")
    func theReportRoundTrips() throws {
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: true,
            validation: .failed(.networkUnavailable),
            validatedAt: now
        )
        let encoded = try DaemonWireCoding.encode(report)
        #expect(
            try DaemonWireCoding.decode(EnforcementReadinessReport.self, from: encoded)
                == report)
    }

    @Test("A status from before ticket 0007 decodes as never validated")
    func earlierStatusesStillDecode() throws {
        let json = Data(
            """
            {"observedAt": 800000000, "commitment": {"idle": {}}, "enforcement": {"healthy": {}}}
            """.utf8)
        let decoded = try DaemonWireCoding.decode(DaemonStatus.self, from: json)
        #expect(decoded.readiness.activationRefusal(asOf: now) == .neverValidated)
    }

    @Test("The refusal survives the wire inside a daemon error")
    func theRefusalRoundTripsAsAnError() throws {
        for refusal: ActivationValidationRefusal in [
            .neverValidated,
            .validationStale(validatedAt: now),
            .validationFailed(.connectionNotDropped),
        ] {
            let error = DaemonError.enforcementNotValidated(refusal)
            let recovered = try #require(DaemonError(nsError: error.asNSError))
            #expect(recovered == error)
        }
    }

    @Test("The refusal never routes into strengthening")
    func theRefusalIsNotARoutingSignal() {
        // Only "a Commitment is already active" is a routing signal (story 30).
        // A failed enforcement check is a wall, and treating it as a route would
        // send the user into a flow for a Commitment that does not exist.
        #expect(!DaemonError.enforcementNotValidated(.neverValidated).routesToStrengthening)
    }
}

extension EnforcementReadinessReportTests {
    @Test("A passing test cannot override a disabled configuration")
    func passRequiresConfiguration() {
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: false, validation: .passed, validatedAt: now)
        #expect(report.activationRefusal(asOf: now) == .validationFailed(.filterNotArmed))
    }

    @Test("Build 4 wire data remains readable and older readers ignore new metadata")
    func compatibilityAcrossVersions() throws {
        struct LegacyStatus: Decodable {
            let observedAt: Date
            let commitment: CommitmentStatus
            let enforcement: EnforcementHealthStatus
            let readiness: EnforcementReadinessReport
        }
        let legacy = Data(
            """
            {"observedAt":800000000,"commitment":{"idle":{}},"enforcement":{"healthy":{}},
             "readiness":{"filterConfigurationIsEnabled":true,"validation":{"passed":{}},"validatedAt":800000000}}
            """.utf8)
        let decoded = try DaemonWireCoding.decode(DaemonStatus.self, from: legacy)
        #expect(decoded.daemonInstanceID == nil)
        #expect(decoded.statusRevision == nil)
        #expect(decoded.compatibility == nil)
        let modern = DaemonStatus(
            observedAt: now, commitment: .idle, readiness: decoded.readiness,
            daemonInstanceID: UUID(), statusRevision: 3, lastCommandID: UUID(),
            compatibility: DaemonCompatibility(build: "5"))
        let data = try DaemonWireCoding.encode(modern)
        #expect(try DaemonWireCoding.decode(DaemonStatus.self, from: data) == modern)
        let oldReader = try DaemonWireCoding.decode(LegacyStatus.self, from: data)
        #expect(oldReader.readiness == decoded.readiness)
        #expect(oldReader.commitment == decoded.commitment)
        #expect(modern.compatibility?.isCompatibleWithClient == true)
        #expect(
            !DaemonCompatibility(minimumProtocolVersion: 3, maximumProtocolVersion: 4)
                .isCompatibleWithClient)
    }
}
