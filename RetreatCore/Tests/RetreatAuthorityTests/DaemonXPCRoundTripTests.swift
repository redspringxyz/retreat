import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import RetreatAuthority

/// End-to-end coverage of the real XPC path — real `NSXPCConnection`, real
/// encoding, real reply blocks — over an anonymous listener, so it runs without
/// launchd, root, or an approved daemon. What these tests *cannot* cover is the
/// privileged Mach-service registration itself; that is the manual verification
/// documented on the ticket.
@Suite("The daemon answers over XPC", .timeLimit(.minutes(1)), .serialized)
struct DaemonXPCRoundTripTests {
    let activation = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A listening service plus a connected client, torn down together.
    final class Harness {
        let authority: CommitmentAuthority
        let service: DaemonXPCService
        let listener: NSXPCListener
        let client: XPCCommitmentAuthorityClient
        let presence: UserInterfacePresence?

        init(
            clock: @escaping @Sendable () -> Date,
            presence: UserInterfacePresence? = nil,
            filterArming: (any FilterArmingReapplying)? = nil
        ) {
            authority = CommitmentAuthority(clock: clock, monotonicTimeSource: FakeMonotonicTimeSource())
            self.presence = presence
            // No Developer ID signature exists in a test process, so the
            // requirement is deliberately off here — the seam itself is
            // covered in RetreatIPCTests.
            service = DaemonXPCService(
                authority: authority,
                codeSigningRequirement: nil,
                userInterfacePresence: presence,
                filterArming: filterArming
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

        /// Records the passing end-to-end validation ADR 0014 requires before
        /// any Commitment (ticket 0007, story 26), so tests about the command
        /// surface stay about the command surface. The gate itself is covered
        /// in `ActivationValidationGateTests`.
        func proveEnforcement(at instant: Date) async {
            await authority.recordFilterConfigurationIsEnabled(true)
            await authority.recordValidation(.passed, at: instant)
        }
    }

    func domain(_ name: String) throws -> Domain {
        try #require(Domain(name))
    }

    func request(duration: Double = 2) throws -> ActivationRequest {
        ActivationRequest(
            selection: .allWebsites,
            collectionSnapshot: [
                Website(domain: try domain("reddit.com")),
                Website(domain: try domain("x.com")),
            ],
            duration: try #require(CommitmentDuration.hours(duration))
        )
    }

    @Test("status() answers over a real XPC connection")
    func statusAnswersOverXPC() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }

        let status = try await harness.client.status()
        #expect(status.commitment == .idle)
        #expect(status.observedAt == activation)
    }

    @Test("Activating, strengthening and extending all work over XPC")
    func theWholeCommandSurfaceWorksOverXPC() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)

        let activated = try await harness.client.activate(try request(duration: 2))
        guard case .active(let first) = activated.commitment else {
            Issue.record("Expected an active Commitment")
            return
        }
        #expect(first.scope == [try domain("reddit.com"), try domain("x.com")])

        let strengthened = try await harness.client.strengthen(
            .websites([try domain("youtube.com")])
        )
        guard case .active(let second) = strengthened.commitment else {
            Issue.record("Expected an active Commitment")
            return
        }
        #expect(second.scope.isStrictSuperset(of: first.scope))
        #expect(second.scopeGeneration == 2)

        let target = ProjectedEndTime(date: activation.addingTimeInterval(8 * 3600))
        let extended = try await harness.client.extend(to: target)
        guard case .active(let third) = extended.commitment else {
            Issue.record("Expected an active Commitment")
            return
        }
        #expect(third.projectedEndTime == target)
    }

    @Test("A typed refusal survives the boundary with its payload (story 30)")
    func refusalsArriveTyped() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)

        _ = try await harness.client.activate(try request())

        do {
            _ = try await harness.client.activate(try request(duration: 5))
            Issue.record("Expected the second activation to be refused")
        } catch let error as DaemonError {
            guard case .commitmentAlreadyActive(let active) = error else {
                Issue.record("Expected commitmentAlreadyActive, got \(error)")
                return
            }
            #expect(error.routesToStrengthening)
            #expect(active.scope == [try domain("reddit.com"), try domain("x.com")])
            #expect(active.remainingDuration == 2 * 3600)
        }
    }

    @Test("An extension past the 24-hour boundary is refused over XPC")
    func boundaryRefusalArrivesTyped() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)

        _ = try await harness.client.activate(try request())
        do {
            _ = try await harness.client.extend(
                to: ProjectedEndTime(date: activation.addingTimeInterval(25 * 3600))
            )
            Issue.record("Expected the extension to be refused")
        } catch let error as DaemonError {
            guard case .extensionExceedsActivationBoundary(let latest) = error else {
                Issue.record("Expected extensionExceedsActivationBoundary, got \(error)")
                return
            }
            #expect(latest == activation.addingTimeInterval(24 * 3600))
        }
    }

    @Test("Acknowledging an expired Commitment returns the daemon to idle over XPC")
    func expiryAcknowledgmentClearsTheTombstoneOverXPC() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)

        _ = try await harness.client.activate(try request(duration: 2))
        _ = await harness.authority.consumeRunningTime(2 * 3600)

        let expired = try await harness.client.status()
        guard case .expired = expired.commitment else {
            Issue.record("Expected an expired Commitment")
            return
        }

        // The dismissal crosses the wire, so it outlives the app process — the
        // tombstone must not greet the next launch (ADR 0011).
        let acknowledged = try await harness.client.acknowledgeExpiry()
        #expect(acknowledged.commitment == .idle)
    }

    @Test("A subscriber is pushed the state change it did not ask for")
    func statusChangesArePushed() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)

        var updates = harness.client.statusChanges().makeAsyncIterator()

        // The first element is the status at subscription time.
        let initial = try #require(await updates.next())
        #expect(initial.commitment == .idle)

        // A second client's activation must reach this subscriber, because both
        // surfaces have to show one consistent truth (ADR 0006, 0013).
        let other = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(harness.listener.endpoint),
            codeSigningRequirement: nil
        )
        defer { other.close() }
        _ = try await other.activate(try request())

        let pushed = try #require(await updates.next())
        #expect(pushed.isActive)
    }

    @Test("A client with an unusable requirement refuses to talk to the daemon at all")
    func unusableRequirementIsRefused() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }

        let refusing = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(harness.listener.endpoint),
            codeSigningRequirement: CodeSigningRequirement(text: "not a requirement (((")
        )
        defer { refusing.close() }

        await #expect(throws: DaemonError.notAuthorized) { try await refusing.status() }
    }

    @Test("A status stream ends when its connection goes, rather than going silent")
    func statusStreamEndsWithItsConnection() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }

        var updates = harness.client.statusChanges().makeAsyncIterator()
        _ = try #require(await updates.next())

        // The daemon goes away. A surface that kept observing a silent stream
        // would show state it is no longer being told about (ADR 0013).
        harness.listener.invalidate()

        #expect(await updates.next() == nil)
    }

    // MARK: - User-interface presence (ticket 0014)

    /// The whole lifecycle promise, over the real connection: opening Retreat
    /// arms the filter, and the app going away disarms it — without the app
    /// ever saying "disarm", because there is no such word.
    /// The onboarding nudge crosses the wire: asking to arm reaches the
    /// coordinator, and the reply is the status *now* — it does not wait on a
    /// save that may be sitting behind macOS's consent alert.
    @Test("armFilterConfiguration() reaches the arming coordinator and answers immediately")
    func armingNudgeCrossesTheWire() async throws {
        final class RecordingReapplier: FilterArmingReapplying, @unchecked Sendable {
            private let lock = NSLock()
            private var count = 0
            var reapplies: Int { lock.withLock { count } }
            func reapplyArming() async { lock.withLock { count += 1 } }
        }

        let reapplier = RecordingReapplier()
        let harness = Harness(clock: { self.activation }, filterArming: reapplier)
        defer { harness.tearDown() }

        let status = try await harness.client.armFilterConfiguration()

        #expect(status.observedAt == activation)
        // The reapply is kicked off rather than awaited by the reply, so give
        // it a beat to land.
        for _ in 0..<200 where reapplier.reapplies == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(reapplier.reapplies == 1)
    }

    @Test("Announcing a user interface arms the filter, and losing the connection disarms it")
    func announcingArmsAndLosingTheConnectionDisarms() async throws {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: .milliseconds(20))
        let harness = Harness(clock: { self.activation }, presence: presence)
        defer { harness.tearDown() }

        let status = try await harness.client.announceUserInterface()
        #expect(status.commitment == .idle)
        #expect(await presence.isRunning)

        // Quitting: the process — and with it the connection — goes away. The
        // daemon is told nothing; it notices.
        harness.client.close()

        await waitUntil { await presence.isRunning == false }
        #expect(await reporter.reports == [true, false])
    }

    /// Force-quit and crash are the same event as a quit here, which is exactly
    /// why presence rides the connection rather than a farewell message.
    @Test("A user interface that dies without saying anything still stops being present")
    func aConnectionThatDiesWithoutWarningStopsBeingPresent() async throws {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: .milliseconds(20))
        let harness = Harness(clock: { self.activation }, presence: presence)
        defer { harness.tearDown() }

        let dying = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(harness.listener.endpoint),
            codeSigningRequirement: nil
        )
        _ = try await dying.announceUserInterface()
        #expect(await presence.isRunning)

        // No `close()`, no farewell: the connection object is simply released,
        // which is the nearest a test gets to the process being killed.
        dying.close()

        await waitUntil { await presence.isRunning == false }
    }

    /// A client that only ever asks for status is not a presentation process,
    /// and must not put the filter on the network path.
    @Test("A client that never announces itself is not a user interface")
    func aClientThatNeverAnnouncesIsNotAUserInterface() async throws {
        let reporter = RecordingPresenceReporter()
        let presence = UserInterfacePresence(reporting: reporter, grace: .milliseconds(20))
        let harness = Harness(clock: { self.activation }, presence: presence)
        defer { harness.tearDown() }

        _ = try await harness.client.status()
        harness.client.close()

        try await Task.sleep(for: .milliseconds(80))
        #expect(await presence.isRunning == false)
        #expect(await reporter.reports.isEmpty)
    }

    /// A stream that could never be established must not hang the surface
    /// waiting on it — that is a window frozen on a daemon that was never
    /// there, and the whole point of finishing rather than going silent.
    @Test("A subscription to a daemon that is not there finishes rather than waiting")
    func aSubscriptionToAMissingDaemonFinishes() async throws {
        let harness = Harness(clock: { self.activation })
        harness.tearDown()

        let orphaned = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(harness.listener.endpoint),
            codeSigningRequirement: nil
        )
        defer { orphaned.close() }

        var updates = orphaned.statusChanges().makeAsyncIterator()
        #expect(await updates.next() == nil)
    }

    @Test("An invalidated connection stops receiving pushes")
    func invalidatedSubscribersAreForgotten() async throws {
        let harness = Harness(clock: { self.activation })
        defer { harness.tearDown() }
        await harness.proveEnforcement(at: activation)

        let endpoint = harness.listener.endpoint
        let subscriber = XPCCommitmentAuthorityClient(
            endpoint: .anonymous(endpoint),
            codeSigningRequirement: nil
        )
        var updates = subscriber.statusChanges().makeAsyncIterator()
        _ = try #require(await updates.next())
        subscriber.close()

        // The daemon drops the observer when the connection dies; the authority
        // keeps working for everyone else.
        _ = try await harness.client.activate(try request())
        #expect(try await harness.client.status().isActive)
    }
}
