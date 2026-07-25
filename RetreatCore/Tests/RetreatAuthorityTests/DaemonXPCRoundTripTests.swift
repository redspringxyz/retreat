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

        init(clock: @escaping @Sendable () -> Date) {
            authority = CommitmentAuthority(clock: clock)
            // No Developer ID signature exists in a test process, so the
            // requirement is deliberately off here — the seam itself is
            // covered in RetreatIPCTests.
            service = DaemonXPCService(authority: authority, codeSigningRequirement: nil)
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
