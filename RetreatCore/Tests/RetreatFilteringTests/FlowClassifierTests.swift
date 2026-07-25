import Foundation
import RetreatCore
import Testing

@testable import RetreatFiltering

@Suite("The provider's hot path: learning, generations, and the peek budget")
struct FlowClassifierTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func scope(_ generation: Int, _ names: String...) throws -> EnforcementDirective {
        EnforcementDirective(
            scope: Scope(
                generation: generation,
                domains: Set(try names.map { try #require(Domain($0)) })
            ),
            publishedAt: now
        )
    }

    @Test("A classifier with no directive enforces nothing")
    func noDirectiveEnforcesNothing() {
        let classifier = FlowClassifier()
        let result = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "reddit.com"), now: now)
        #expect(result.disposition == .allowAndRelease)
        #expect(classifier.enforcedGeneration == 0)
    }

    @Test("A named flow teaches the classifier its address")
    func namedFlowTeachesItsAddress() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let address = FlowAddress("151.101.1.140")

        // A named flow to a scoped host: dropped, and the association learned.
        #expect(
            classifier.classifyNewFlow(
                FlowEvidence(remoteHostname: "old.reddit.com", remoteAddress: address),
                now: now
            ).disposition == .drop)

        // A later address-only flow to the same host is now attributable.
        let addressOnly = classifier.classifyNewFlow(
            FlowEvidence(remoteAddress: address),
            now: now.addingTimeInterval(1)
        )
        #expect(addressOnly.attribution == .scoped)
        #expect(addressOnly.disposition == .drop)
    }

    @Test("An address shared with an unscoped Website becomes ambiguous, and is allowed")
    func sharedAddressBecomesAmbiguous() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let address = FlowAddress("151.101.1.140")

        _ = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "reddit.com", remoteAddress: address), now: now)
        _ = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "unrelated.example", remoteAddress: address), now: now)

        let result = classifier.classifyNewFlow(FlowEvidence(remoteAddress: address), now: now)
        #expect(result.attribution == .ambiguous)
        #expect(result.disposition == .allowAndRelease)
        #expect(classifier.diagnosticCounters.ambiguousFlowsAllowed == 1)
    }

    /// A flow still under inspection is judged against the Scope in force
    /// *now*, not the one in force when it started. This is what "deny on the
    /// next read or write" buys — note that it reaches flows opened *during* a
    /// Commitment, not connections that predate one, which were released the
    /// moment they were classified against an empty Scope.
    @Test("A strengthened Scope drops a flow that is still under inspection")
    func strengtheningReachesFlowsStillUnderInspection() throws {
        let classifier = FlowClassifier(directive: try scope(1, "example.com"))
        let address = FlowAddress("151.101.1.140")

        let held = classifier.classifyNewFlow(FlowEvidence(remoteAddress: address), now: now)
        #expect(held.disposition == .allowUnderInspection(peekBytes: 4096))

        // The user strengthens, and a named flow reveals what the address is.
        classifier.adopt(try scope(2, "example.com", "reddit.com"))
        _ = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "reddit.com", remoteAddress: address), now: now)

        let denied = classifier.classifyInspectedFlow(
            FlowEvidence(remoteAddress: address),
            bytesInspected: 64,
            now: now
        )
        #expect(denied.disposition == .drop)
        #expect(classifier.enforcedGeneration == 2)
    }

    @Test("A flow that stays unattributed is released once its peek budget runs out")
    func peekBudgetIsBounded() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let evidence = FlowEvidence(remoteAddress: FlowAddress("203.0.113.7"))

        #expect(
            classifier.classifyInspectedFlow(evidence, bytesInspected: 4095, now: now).disposition
                == .allowUnderInspection(peekBytes: 4096))
        #expect(
            classifier.classifyInspectedFlow(evidence, bytesInspected: 4096, now: now).disposition
                == .allowAndRelease)
    }

    @Test("Adopting an idle directive forgets every association")
    func disarmingForgetsAssociations() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let address = FlowAddress("151.101.1.140")
        _ = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "reddit.com", remoteAddress: address), now: now)
        #expect(classifier.diagnosticCounters.associatedAddressCount == 1)

        classifier.adopt(.idle(publishedAt: now))
        #expect(classifier.diagnosticCounters.associatedAddressCount == 0)
        #expect(classifier.enforcedGeneration == 0)

        // And the forgotten association cannot attribute anything afterwards.
        classifier.adopt(try scope(3, "reddit.com"))
        #expect(
            classifier.classifyNewFlow(FlowEvidence(remoteAddress: address), now: now).attribution
                == .unattributed)
    }

    @Test("Counters add up")
    func countersAddUp() throws {
        let classifier = FlowClassifier(directive: try scope(4, "reddit.com"))
        _ = classifier.classifyNewFlow(FlowEvidence(remoteHostname: "reddit.com"), now: now)
        _ = classifier.classifyNewFlow(FlowEvidence(remoteHostname: "example.com"), now: now)
        _ = classifier.classifyNewFlow(FlowEvidence(), now: now)

        let counters = classifier.diagnosticCounters
        #expect(counters.scopeGeneration == 4)
        #expect(counters.flowsClassified == 3)
        #expect(counters.flowsDropped == 1)
        #expect(counters.flowsReleased == 1)
        #expect(counters.flowsHeldForInspection == 1)
        #expect(counters.unattributedFlowsAllowed == 1)
    }

    /// `ambiguousFlowsAllowed` is what issue #15's architecture-rejection case
    /// is read from, so a chatty connection must not be able to inflate it.
    @Test("Re-judging a held flow does not re-count it")
    func reJudgingDoesNotInflateCounters() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let evidence = FlowEvidence(remoteAddress: FlowAddress("203.0.113.7"))

        _ = classifier.classifyNewFlow(evidence, now: now)
        for offset in stride(from: 0, to: 4096, by: 512) {
            _ = classifier.classifyInspectedFlow(evidence, bytesInspected: offset, now: now)
        }

        let counters = classifier.diagnosticCounters
        #expect(counters.flowsClassified == 1)
        #expect(counters.unattributedFlowsAllowed == 1)
        #expect(counters.flowsHeldForInspection == 1)
        #expect(counters.flowsReleased == 0)
    }

    @Test("A held flow that becomes attributable moves from held to dropped")
    func heldFlowMovesToDropped() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let address = FlowAddress("151.101.1.140")
        let nameless = FlowEvidence(remoteAddress: address)

        _ = classifier.classifyNewFlow(nameless, now: now)
        #expect(classifier.diagnosticCounters.flowsHeldForInspection == 1)

        _ = classifier.classifyNewFlow(
            FlowEvidence(remoteHostname: "reddit.com", remoteAddress: address), now: now)
        _ = classifier.classifyInspectedFlow(nameless, bytesInspected: 128, now: now)

        let counters = classifier.diagnosticCounters
        #expect(counters.flowsHeldForInspection == 0)
        #expect(counters.flowsDropped == 2)
    }

    @Test("The held gauge never goes negative")
    func heldGaugeNeverGoesNegative() throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        _ = classifier.classifyInspectedFlow(
            FlowEvidence(remoteHostname: "example.com"), bytesInspected: 8, now: now)
        #expect(classifier.diagnosticCounters.flowsHeldForInspection == 0)
    }

    @Test("Concurrent classification is safe")
    func concurrentClassificationIsSafe() async throws {
        let classifier = FlowClassifier(directive: try scope(1, "reddit.com"))
        let now = now

        await withTaskGroup(of: Void.self) { group in
            for index in 0..<200 {
                group.addTask {
                    _ = classifier.classifyNewFlow(
                        FlowEvidence(
                            remoteHostname: index.isMultiple(of: 2)
                                ? "reddit.com" : "example.com",
                            remoteAddress: FlowAddress("198.51.100.\(index % 32)")
                        ),
                        now: now
                    )
                }
            }
        }

        let counters = classifier.diagnosticCounters
        #expect(counters.flowsClassified == 200)
        #expect(counters.flowsDropped == 100)
    }
}
