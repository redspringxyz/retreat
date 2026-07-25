import Foundation
import RetreatCore
import Testing

@testable import RetreatFiltering

/// The ticket's acceptance criterion: "scoped domain and subdomain dropped;
/// sibling of a narrow subdomain allowed; unattributed flow allowed; allow
/// verdicts are release-from-inspection."
@Suite("Evidence-bounded flow attribution (issue #15, stories 47–51)")
struct EvidenceBoundedPolicyTests {
    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    func matcher(_ names: String...) throws -> DomainMatcher {
        DomainMatcher(domains: try names.map { try #require(Domain($0)) })
    }

    func classify(
        _ evidence: FlowEvidence,
        matcher: DomainMatcher,
        associations: NameAddressAssociations = NameAddressAssociations(),
        scopeIsEnforcing: Bool = true
    ) -> FlowClassification {
        EvidenceBoundedPolicy.classify(
            evidence,
            matcher: matcher,
            associations: associations,
            scopeIsEnforcing: scopeIsEnforcing,
            now: now
        )
    }

    // MARK: - Hostname evidence

    @Test("A flow to a domain in Scope is dropped")
    func scopedDomainIsDropped() throws {
        let result = classify(
            FlowEvidence(remoteHostname: "reddit.com"),
            matcher: try matcher("reddit.com")
        )
        #expect(result.attribution == .scoped)
        #expect(result.disposition == .drop)
    }

    @Test("A flow to a subdomain of a domain in Scope is dropped")
    func subdomainIsDropped() throws {
        let matcher = try matcher("reddit.com")
        for host in ["old.reddit.com", "www.reddit.com", "a.b.c.reddit.com", "REDDIT.COM."] {
            #expect(
                classify(FlowEvidence(remoteHostname: host), matcher: matcher).disposition
                    == .drop)
        }
    }

    @Test("A sibling of a narrow subdomain in Scope is allowed (ADR 0002, story 4)")
    func siblingOfNarrowSubdomainIsAllowed() throws {
        let matcher = try matcher("old.reddit.com")

        #expect(
            classify(FlowEvidence(remoteHostname: "old.reddit.com"), matcher: matcher)
                .disposition == .drop)
        #expect(
            classify(FlowEvidence(remoteHostname: "deep.old.reddit.com"), matcher: matcher)
                .disposition == .drop)

        for sibling in ["new.reddit.com", "reddit.com", "www.reddit.com"] {
            let result = classify(FlowEvidence(remoteHostname: sibling), matcher: matcher)
            #expect(result.attribution == .unscoped, "\(sibling) should not be in Scope")
            #expect(result.disposition == .allowAndRelease)
        }
    }

    @Test("Allow verdicts release the flow from further inspection (performance budget)")
    func allowVerdictsReleaseFromInspection() throws {
        let matcher = try matcher("reddit.com")
        let allowed = classify(FlowEvidence(remoteHostname: "example.com"), matcher: matcher)
        #expect(allowed.disposition.releasesFromInspection)
        #expect(!allowed.disposition.isDrop)
    }

    @Test("Unrelated Websites stay reachable while a Commitment is active (story 51)")
    func unrelatedWebsitesRemainReachable() throws {
        let matcher = try matcher("reddit.com", "old.news.example")
        for host in ["example.com", "news.example", "notreddit.com", "reddit.com.evil.example"] {
            #expect(
                classify(FlowEvidence(remoteHostname: host), matcher: matcher).disposition
                    == .allowAndRelease)
        }
    }

    // MARK: - No evidence

    @Test("A flow with no evidence at all is allowed")
    func unattributedFlowIsAllowed() throws {
        let result = classify(FlowEvidence(), matcher: try matcher("reddit.com"))
        #expect(result.attribution == .unattributed)
        #expect(!result.disposition.isDrop)
    }

    @Test("An address with no observed association is allowed")
    func addressWithoutAssociationIsAllowed() throws {
        let result = classify(
            FlowEvidence(remoteAddress: FlowAddress("93.184.216.34")),
            matcher: try matcher("reddit.com")
        )
        #expect(result.attribution == .unattributed)
        #expect(!result.disposition.isDrop)
    }

    @Test("An unattributed flow is held for a bounded peek while a Scope is in force")
    func unattributedFlowIsHeldForABoundedPeek() throws {
        let result = classify(FlowEvidence(), matcher: try matcher("reddit.com"))
        #expect(
            result.disposition
                == .allowUnderInspection(peekBytes: EvidenceBoundedPolicy.inspectionPeekBytes))
    }

    @Test("With nothing in Scope every flow is released immediately")
    func nothingInScopeReleasesEverything() {
        let matcher = DomainMatcher(domains: [])
        for evidence in [
            FlowEvidence(),
            FlowEvidence(remoteHostname: "reddit.com"),
            FlowEvidence(remoteAddress: FlowAddress("93.184.216.34")),
        ] {
            let result = classify(evidence, matcher: matcher, scopeIsEnforcing: false)
            #expect(result.disposition == .allowAndRelease)
        }
    }

    // MARK: - Address evidence through associations

    @Test("An address seen only under scoped names is positively attributed and dropped")
    func addressSeenOnlyUnderScopedNamesIsDropped() throws {
        let address = FlowAddress("151.101.1.140")
        var associations = NameAddressAssociations()
        associations.record(hostname: "reddit.com", address: address, now: now)
        associations.record(hostname: "old.reddit.com", address: address, now: now)

        let result = classify(
            FlowEvidence(remoteAddress: address),
            matcher: try matcher("reddit.com"),
            associations: associations
        )
        #expect(result.attribution == .scoped)
        #expect(result.disposition == .drop)
    }

    @Test("Shared infrastructure is ambiguous, and ambiguity is allowed (issue #15)")
    func sharedInfrastructureIsAllowed() throws {
        let address = FlowAddress("151.101.1.140")
        var associations = NameAddressAssociations()
        associations.record(hostname: "reddit.com", address: address, now: now)
        associations.record(hostname: "unrelated.example", address: address, now: now)

        let result = classify(
            FlowEvidence(remoteAddress: address),
            matcher: try matcher("reddit.com"),
            associations: associations
        )
        #expect(result.attribution == .ambiguous)
        #expect(result.disposition == .allowAndRelease)
    }

    @Test("An address seen only under unscoped names is allowed and released")
    func addressSeenOnlyUnderUnscopedNamesIsReleased() throws {
        let address = FlowAddress("93.184.216.34")
        var associations = NameAddressAssociations()
        associations.record(hostname: "example.com", address: address, now: now)

        let result = classify(
            FlowEvidence(remoteAddress: address),
            matcher: try matcher("reddit.com"),
            associations: associations
        )
        #expect(result.attribution == .unscoped)
        #expect(result.disposition == .allowAndRelease)
    }

    @Test("The flow's own hostname outranks any association for its address")
    func hostnameOutranksAssociation() throws {
        let address = FlowAddress("151.101.1.140")
        var associations = NameAddressAssociations()
        associations.record(hostname: "reddit.com", address: address, now: now)

        let result = classify(
            FlowEvidence(remoteHostname: "example.com", remoteAddress: address),
            matcher: try matcher("reddit.com"),
            associations: associations
        )
        #expect(result.attribution == .unscoped)
    }

    @Test("An expired association attributes nothing")
    func expiredAssociationAttributesNothing() throws {
        let address = FlowAddress("151.101.1.140")
        var associations = NameAddressAssociations(limits: .init(lifetime: 60))
        associations.record(hostname: "reddit.com", address: address, now: now)

        let result = EvidenceBoundedPolicy.classify(
            FlowEvidence(remoteAddress: address),
            matcher: try matcher("reddit.com"),
            associations: associations,
            scopeIsEnforcing: true,
            now: now.addingTimeInterval(61)
        )
        #expect(result.attribution == .unattributed)
        #expect(!result.disposition.isDrop)
    }
}
