import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// What opening Retreat does to the daemon, and what a lost daemon does to the
/// window (ADR 0013, 0014; stories 53–58; ticket 0014).
@MainActor
struct DaemonSessionTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func session(
        authority: StubCommitmentAuthorityClient,
        adopted: @escaping @MainActor (DaemonStatus) -> Void = { _ in }
    ) -> DaemonSession {
        DaemonSession(
            authority: authority,
            adopt: adopted,
            reconnectionInterval: .milliseconds(5)
        )
    }

    /// ADR 0014's opening sentence, as one act: opening Retreat announces the
    /// user interface — which is what arms the filter — and validates the
    /// enforcement path.
    @Test func openingRetreatAnnouncesItselfWithoutCompetingWithSetup() async throws {
        let authority = StubCommitmentAuthorityClient()
        let running = Task { await session(authority: authority).run() }
        defer { running.cancel() }

        try await pollUntil { authority.userInterfaceAnnouncements == 1 }
        try await pollUntil { authority.subscriberCount == 1 }
        #expect(authority.validationRequests == 0)
    }

    @Test func theSessionAdoptsEveryStatusTheDaemonPushes() async throws {
        let authority = StubCommitmentAuthorityClient()
        var adopted: [DaemonStatus] = []
        let running = Task {
            await session(authority: authority) { adopted.append($0) }.run()
        }
        defer { running.cancel() }

        try await pollUntil { !adopted.isEmpty }
        authority.publish(
            DaemonStatus(observedAt: start, commitment: .expired(endedAt: start))
        )

        try await pollUntil { adopted.contains { $0.commitment == .expired(endedAt: start) } }
    }

    /// A daemon that restarts has never heard of this process, so re-subscribing
    /// is not enough — the window would come back visible but no longer counted
    /// as a running user interface, and the filter would disarm underneath it.
    @Test func aReconnectingSessionAnnouncesItselfAgain() async throws {
        let authority = StubCommitmentAuthorityClient()
        let running = Task { await session(authority: authority).run() }
        defer { running.cancel() }
        try await pollUntil { authority.subscriberCount == 1 }

        authority.loseConnection()

        try await pollUntil { authority.userInterfaceAnnouncements == 2 }
    }

    /// The status stream finishes when the connection goes. A window that then
    /// stopped observing would show state it is no longer being told about, so
    /// the session subscribes again and keeps doing so.
    @Test func aReconnectedSessionAdoptsStatusAgain() async throws {
        let authority = StubCommitmentAuthorityClient()
        var adopted: [DaemonStatus] = []
        let running = Task {
            await session(authority: authority) { adopted.append($0) }.run()
        }
        defer { running.cancel() }
        try await pollUntil { authority.subscriberCount == 1 }

        authority.loseConnection()
        try await pollUntil { authority.userInterfaceAnnouncements == 2 }
        authority.publish(
            DaemonStatus(observedAt: start, commitment: .expired(endedAt: start))
        )

        try await pollUntil { adopted.contains { $0.commitment == .expired(endedAt: start) } }
    }

    /// ADR 0014 disarms on quitting an idle Retreat, not on closing its window.
    /// A session that a window owned would take the filter down on ⌘W and put
    /// it back on reopening — so the session is started, not awaited, and a
    /// second window is not a second announcement.
    @Test func startingTheSessionTwiceIsOneSession() async throws {
        let authority = StubCommitmentAuthorityClient()
        let session = session(authority: authority)
        defer { session.stop() }

        session.start()
        session.start()

        try await pollUntil { authority.userInterfaceAnnouncements == 1 }
        try await Task.sleep(for: .milliseconds(50))
        #expect(authority.userInterfaceAnnouncements == 1)
    }

    /// A verdict the daemon established moments ago describes the same network
    /// path this connection is on. Without this, a daemon that flaps would be
    /// re-probed on every reconnection — real connections to the controlled
    /// test domain every few seconds, for as long as the flapping lasted.
    @Test func aFreshVerdictIsReusedRatherThanReEstablished() async throws {
        let authority = StubCommitmentAuthorityClient(
            currentStatus: DaemonStatus(
                observedAt: start,
                commitment: .idle,
                readiness: EnforcementReadinessReport(
                    filterConfigurationIsEnabled: true,
                    validation: .passed,
                    validatedAt: start
                )
            )
        )
        let running = Task { await session(authority: authority).run() }
        defer { running.cancel() }
        try await pollUntil { authority.subscriberCount == 1 }

        // The daemon flaps: the session reconnects, and announces again.
        authority.loseConnection()

        try await pollUntil { authority.userInterfaceAnnouncements == 2 }
        #expect(authority.validationRequests == 0)
    }

    /// And a verdict too old to act on is re-established, because that is the
    /// same window the activation flow and the daemon's own gate measure
    /// against — a Commitment must never rest on evidence any of them would
    /// call stale.
    @Test func aStaleVerdictIsLeftToTheReadinessOwner() async throws {
        let stale = start.addingTimeInterval(-EnforcementReadinessReport.maximumValidationAge - 1)
        let authority = StubCommitmentAuthorityClient(
            currentStatus: DaemonStatus(
                observedAt: start,
                commitment: .idle,
                readiness: EnforcementReadinessReport(
                    filterConfigurationIsEnabled: true,
                    validation: .passed,
                    validatedAt: stale
                )
            )
        )
        let running = Task { await session(authority: authority).run() }
        defer { running.cancel() }

        try await pollUntil { authority.subscriberCount == 1 }
        #expect(authority.validationRequests == 0)
    }

    /// No daemon is installed yet, or it is not running. The session must keep
    /// trying rather than give up on the first refusal — but it must not
    /// pretend anything about enforcement in the meantime, which it cannot,
    /// because it only ever adopts what the daemon says.
    @Test func aDaemonThatCannotBeReachedIsRetriedAndClaimsNothing() async throws {
        let authority = StubCommitmentAuthorityClient()
        authority.announcementFailure = .daemonUnavailable(detail: "not installed")
        var adopted: [DaemonStatus] = []
        let running = Task {
            await session(authority: authority) { adopted.append($0) }.run()
        }
        defer { running.cancel() }

        try await pollUntil { authority.userInterfaceAnnouncements >= 2 }
        #expect(adopted.isEmpty)
    }
}
