import Foundation
import RetreatCore
import Testing

@testable import RetreatFiltering

/// ADR 0011 and stories 81 and 85: the filter sees every connection this Mac
/// makes, which makes it the one component that could most easily become a
/// surveillance product. Its diagnostics are therefore counters and one
/// generation number — never a domain, a hostname, or an address.
@Suite("The filter's diagnostics record no browsing")
struct FilterDiagnosticsPrivacyTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    @Test("Counters printed for diagnostics name no host the filter saw")
    func countersNameNoHost() throws {
        let directive = EnforcementDirective(
            scope: Scope(
                generation: 2,
                domains: [try #require(Domain("reddit.com"))]
            ),
            publishedAt: now
        )
        let classifier = FlowClassifier(directive: directive)

        _ = classifier.classifyNewFlow(
            FlowEvidence(
                remoteHostname: "old.reddit.com",
                remoteAddress: FlowAddress("151.101.1.140")
            ),
            now: now
        )
        _ = classifier.classifyNewFlow(
            FlowEvidence(
                remoteHostname: "private.example",
                remoteAddress: FlowAddress("203.0.113.9")
            ),
            now: now
        )

        let rendered = classifier.diagnosticCounters.description
        for secret in [
            "reddit", "old.reddit.com", "private.example", "151.101.1.140", "203.0.113.9",
        ] {
            #expect(!rendered.contains(secret), "diagnostics leaked \(secret)")
        }
        #expect(rendered.contains("dropped=1"))
        #expect(rendered.contains("released=1"))
    }

    /// The counters must not gain a field that is a record of *what* rather
    /// than *how many*. Any new field has to be weighed against ADR 0011, and
    /// this list is where that weighing is recorded.
    @Test("The counters have only the fields ADR 0011 allows")
    func countersHaveOnlyCountFields() throws {
        let mirror = Mirror(reflecting: FilterCounters())
        let fields = Set(mirror.children.compactMap(\.label))

        #expect(
            fields == [
                "scopeGeneration", "flowsClassified", "flowsDropped", "flowsReleased",
                "flowsHeldForInspection", "ambiguousFlowsAllowed", "unattributedFlowsAllowed",
                "associationsRecorded", "associatedAddressCount",
            ])

        // Every value is a count. A string or a date would be the first step
        // toward a per-flow record.
        for child in mirror.children {
            #expect(child.value is Int, "\(child.label ?? "?") is not a count")
        }
    }

    @Test("The counters are not encodable, so they cannot become a file")
    func countersAreNotEncodable() {
        #expect(!(FilterCounters() is any Encodable))
    }
}
