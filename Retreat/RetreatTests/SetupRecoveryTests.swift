import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

@MainActor
struct SetupRecoveryTests {
    private func status(
        enabled: Bool = false, failure: FilterConfigurationFailure? = nil,
        compatibility: DaemonCompatibility? = DaemonCompatibility()
    ) -> DaemonStatus {
        DaemonStatus(
            observedAt: .now, commitment: .idle,
            readiness: EnforcementReadinessReport(
                filterConfigurationIsEnabled: enabled, configurationFailure: failure
            ), compatibility: compatibility
        )
    }

    @Test func newlyRegisteredServiceIsAnnouncedBeforeTheFirstConsentRequest() async throws {
        let authority = StubCommitmentAuthorityClient(currentStatus: status())
        let session = DaemonSession(authority: authority, adopt: { _ in })
        let consent = DaemonFilterConsentSource(authority: authority, session: session)
        consent.requestConsent()
        consent.requestConsent()
        try await pollUntil { !consent.isRequesting }
        #expect(authority.userInterfaceAnnouncements == 1)
        #expect(authority.armingRequests == 1)
        #expect(consent.state == .waiting)
        #expect(consent.obstacle == nil)
        await consent.refresh()
        consent.requestConsent()
        #expect(authority.armingRequests == 1)
        authority.publish(status(enabled: true))
        await consent.refresh()
        #expect(consent.state == .granted)
    }

    @Test func denialStopsAutomaticRequestsAndAnExplicitRetryReconciles() async throws {
        let authority = StubCommitmentAuthorityClient(currentStatus: status(failure: .permissionDenied))
        let session = DaemonSession(authority: authority, adopt: { _ in })
        let consent = DaemonFilterConsentSource(authority: authority, session: session)
        await consent.refresh()
        #expect(consent.obstacle == .filterPermissionDenied)
        for _ in 0..<3 {
            consent.requestConsent()
            await consent.refresh()
        }
        #expect(authority.armingRequests == 0)
        consent.askAgain()
        try await pollUntil { !consent.isRequesting }
        #expect(authority.armingRequests == 1)
        authority.publish(status(enabled: true))
        await consent.refresh()
        #expect(consent.state == .granted)
        #expect(consent.obstacle == nil)
    }

    @Test func anOlderDaemonCannotArmOrPassReview() async throws {
        let authority = StubCommitmentAuthorityClient(currentStatus: status(compatibility: nil))
        let session = DaemonSession(authority: authority, adopt: { _ in })
        let consent = DaemonFilterConsentSource(authority: authority, session: session)
        consent.requestConsent()
        try await pollUntil { !consent.isRequesting }
        #expect(consent.obstacle == .incompatibleDaemon)
        #expect(authority.armingRequests == 0)
        let checker = DaemonEnforcementReadinessChecker(authority: authority)
        #expect(await checker.checkReadiness() == .notReady(.incompatibleDaemon))
        #expect(await checker.runEnforcementTest() == .didNotPass(.incompatibleDaemon))
    }

    @Test func aLostStreamMarksTheLastStatusDisconnectedBeforeReconnect() async throws {
        let authority = StubCommitmentAuthorityClient(currentStatus: status())
        var disconnected = false
        let session = DaemonSession(
            authority: authority, adopt: { _ in }, reconnectionInterval: .seconds(60),
            disconnected: { disconnected = true }
        )
        session.start()
        defer { session.stop() }
        try await pollUntil { authority.subscriberCount == 1 }
        authority.loseConnection()
        try await pollUntil { disconnected }
        #expect(authority.userInterfaceAnnouncements == 1)
        _ = try await session.announce()
        try await pollUntil { authority.subscriberCount == 1 }
    }

    @Test func diagnosticsNeverCopyScopeAddressesOrFreeformBuildMetadata() {
        let commitment = SampleCollection.activeStatus()
        let sample = DaemonStatus(
            observedAt: .now, commitment: commitment.commitment, statusRevision: 42,
            compatibility: DaemonCompatibility(build: "private.example 192.0.2.5 /Users/name")
        )
        let model = OnboardingModel(
            systemExtension: StubSystemExtensionApproval(), backgroundItem: StubBackgroundItemApproval(),
            filterConsent: StubFilterConsent(), enforcementTest: StubEnforcementTest(),
            enforcement: StubEnforcementStatusSource(), settings: RecordedSystemSettings(),
            currentStatus: { sample }
        )
        let report = model.diagnostics
        #expect(report.contains("revision=42"))
        for sensitive in ["private.example", "192.0.2.5", "/Users", "scope", "reddit.com"] {
            #expect(!report.contains(sensitive))
        }
    }
}
