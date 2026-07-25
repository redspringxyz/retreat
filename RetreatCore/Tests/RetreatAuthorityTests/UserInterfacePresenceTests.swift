import Foundation
import RetreatCore
import RetreatFiltering
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// Records what presence was reported, in order.
actor RecordingPresenceReporter: UserInterfacePresenceReporting {
    private(set) var reports: [Bool] = []

    func setUserInterfaceIsRunning(_ isRunning: Bool) async {
        reports.append(isRunning)
    }
}

/// Stands in for an `NSXPCConnection` as an identity to key presence on.
private final class Connection {}

@Suite("A presentation process is present for as long as its connection is (ADR 0014)")
struct UserInterfacePresenceTests {
    private let grace: Duration = .milliseconds(30)

    private func waitUntil(
        timeout: Duration = .seconds(5),
        _ condition: @Sendable () async -> Bool
    ) async {
        let giveUpAt = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < giveUpAt {
            if await condition() { return }
            try? await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Timed out")
    }

    @Test("Announcing arms straight away (story 53)")
    func announcingReportsRunning() async {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: grace)
        let connection = Connection()

        await presence.announced(ObjectIdentifier(connection))

        #expect(await presence.isRunning)
        #expect(await reporter.reports == [true])
    }

    @Test("A connection that goes away reports not running, after the grace period (story 54)")
    func losingTheLastConnectionReportsNotRunning() async {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: grace)
        let connection = Connection()
        await presence.announced(ObjectIdentifier(connection))

        await presence.withdrawn(ObjectIdentifier(connection))

        await waitUntil { await reporter.reports == [true, false] }
        #expect(await presence.isRunning == false)
    }

    /// The whole reason presence has a grace period: an app that relaunches, or
    /// a menu bar process that hands over to the main window, must not make the
    /// filter configuration flap.
    @Test("A relaunch inside the grace period never reports not running")
    func aRelaunchInsideTheGracePeriodDoesNotFlap() async {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: .seconds(10))
        let first = Connection()
        let second = Connection()
        await presence.announced(ObjectIdentifier(first))

        await presence.withdrawn(ObjectIdentifier(first))
        await presence.announced(ObjectIdentifier(second))

        #expect(await presence.isRunning)
        #expect(await reporter.reports == [true])
    }

    /// ADR 0014 says "while the Retreat UI is running", and Retreat has two
    /// presentation processes. Either one counts, so presence only falls when
    /// the last of them goes.
    @Test("Two presentation processes both count, and the first to go changes nothing")
    func eitherPresentationProcessCounts() async {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: grace)
        let window = Connection()
        let menuBar = Connection()
        await presence.announced(ObjectIdentifier(window))
        await presence.announced(ObjectIdentifier(menuBar))

        await presence.withdrawn(ObjectIdentifier(window))

        #expect(await presence.isRunning)
        #expect(await reporter.reports == [true])

        await presence.withdrawn(ObjectIdentifier(menuBar))
        await waitUntil { await reporter.reports == [true, false] }
    }

    @Test("Announcing twice on one connection is one presence")
    func announcingTwiceOnOneConnectionIsOnePresence() async {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: grace)
        let connection = Connection()

        await presence.announced(ObjectIdentifier(connection))
        await presence.announced(ObjectIdentifier(connection))
        await presence.withdrawn(ObjectIdentifier(connection))

        await waitUntil { await reporter.reports == [true, false] }
    }

    @Test("A connection that never announced anything is not a presence when it goes")
    func anUnannouncedConnectionIsNotAPresence() async {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: grace)

        await presence.withdrawn(ObjectIdentifier(Connection()))

        try? await Task.sleep(for: .milliseconds(80))
        #expect(await reporter.reports.isEmpty)
    }
}

@Suite("Presence cannot disarm a running Commitment (ADR 0013, stories 55–56)")
struct PresenceDuringACommitmentTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// The acceptance criterion the ticket states protocol-level: nothing the
    /// app can say reaches the daemon's disarm while a Commitment is active.
    /// The app's *only* way to affect arming is to stop being present, and this
    /// is what that does — through the real coordinator, not a policy value.
    @Test("The last presentation process going away leaves an active Commitment armed")
    func losingEveryPresentationProcessKeepsAnActiveCommitmentArmed() async throws {
        let authority = CommitmentAuthority(clock: { self.activation })
        let configuration = RecordingFilterConfiguration()
        let coordinator = FilterArmingCoordinator(
            authority: authority,
            configuration: configuration,
            directives: InMemoryEnforcementDirectiveStore(),
            clock: { self.activation }
        )
        let presence = UserInterfacePresence(reporting: coordinator, grace: .milliseconds(10))
        await coordinator.start()

        let connection = Connection()
        await presence.announced(ObjectIdentifier(connection))
        _ = try await authority.activate(
            ActivationRequest(
                selection: .allWebsites,
                collectionSnapshot: [Website(domain: try #require(Domain("reddit.com")))],
                duration: try #require(CommitmentDuration.hours(2))
            )
        )

        await presence.withdrawn(ObjectIdentifier(connection))
        try await Task.sleep(for: .milliseconds(100))

        #expect(await coordinator.armingState == .armed)
        #expect(configuration.calls == [.disarmed, .armed])
    }
}
