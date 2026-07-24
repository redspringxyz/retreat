import Foundation
import Testing

@testable import RetreatCore

@Suite("Scope resolution and strengthening (ADR 0003, 0005)")
struct ScopeResolutionTests {
    let social = Group(name: "Social")
    let news = Group(name: "News")
    let video = Group(name: "Video")

    var websites: [Website] {
        [
            Website(domain: Domain("reddit.com")!, groups: [social.id, news.id]),
            Website(domain: Domain("twitter.com")!, groups: [social.id]),
            Website(domain: Domain("nytimes.com")!, groups: [news.id]),
            Website(domain: Domain("youtube.com")!, groups: [video.id]),
            Website(domain: Domain("example.com")!),  // ungrouped
        ]
    }

    @Test("Selecting one Group resolves to exactly its members")
    func singleGroup() {
        let selection = CommitmentSelection.groups(NonEmptySet(social.id))
        let domains = selection.resolvedDomains(from: websites)
        #expect(domains == [Domain("reddit.com")!, Domain("twitter.com")!])
    }

    @Test("Multiple Groups use union semantics — shared Websites counted once")
    func unionSemantics() {
        let selection = CommitmentSelection.groups(NonEmptySet(social.id, news.id))
        let domains = selection.resolvedDomains(from: websites)
        #expect(
            domains == [
                Domain("reddit.com")!, Domain("twitter.com")!, Domain("nytimes.com")!,
            ])
    }

    @Test("All Websites includes every Website, including ungrouped ones")
    func allWebsitesIncludesUngrouped() {
        let domains = CommitmentSelection.allWebsites.resolvedDomains(from: websites)
        #expect(domains.count == websites.count)
        #expect(domains.contains(Domain("example.com")!))
    }

    @Test("Group selection excludes ungrouped Websites")
    func groupSelectionExcludesUngrouped() {
        let selection = CommitmentSelection.groups(NonEmptySet(social.id, news.id, video.id))
        let domains = selection.resolvedDomains(from: websites)
        #expect(!domains.contains(Domain("example.com")!))
    }

    @Test("Resolving a selection produces a first-generation Scope")
    func firstGeneration() {
        let scope = Scope.resolving(.allWebsites, from: websites)
        #expect(scope.generation == 1)
        #expect(scope.domains.count == websites.count)
    }

    @Test("Scope is a value resolved at activation — later collection edits cannot reach it")
    func scopeIndependence() {
        var collection = websites
        let scope = Scope.resolving(.groups(NonEmptySet(social.id)), from: collection)
        collection.removeAll { $0.domain == Domain("twitter.com")! }
        #expect(scope.domains.contains(Domain("twitter.com")!))
    }

    // MARK: Strengthening

    @Test("Strengthening mints the next generation as a verified strict superset")
    func strengthening() throws {
        let scope = Scope.resolving(.groups(NonEmptySet(social.id)), from: websites)
        let stronger = try scope.strengthened(byAdding: [Domain("youtube.com")!])
        #expect(stronger.generation == scope.generation + 1)
        #expect(stronger.domains.isStrictSuperset(of: scope.domains))
        #expect(stronger.domains.contains(Domain("youtube.com")!))
    }

    @Test("Strengthening with only already-covered domains is refused")
    func strengtheningRequiresNewDomains() {
        let scope = Scope.resolving(.groups(NonEmptySet(social.id)), from: websites)
        #expect(throws: ScopeStrengtheningError.noAdditionalDomains) {
            try scope.strengthened(byAdding: [Domain("reddit.com")!])
        }
        #expect(throws: ScopeStrengtheningError.noAdditionalDomains) {
            try scope.strengthened(byAdding: [])
        }
    }

    @Test("Strengthening by Groups resolves at the moment of strengthening (story 37)")
    func strengtheningResolvesNow() throws {
        var collection = websites
        let scope = Scope.resolving(.groups(NonEmptySet(social.id)), from: collection)

        // The collection changes between activation and strengthening.
        collection.append(Website(domain: Domain("tiktok.com")!, groups: [video.id]))

        let stronger = try scope.strengthened(
            byResolving: .groups(NonEmptySet(video.id)), from: collection)
        #expect(stronger.domains.contains(Domain("tiktok.com")!))
        #expect(stronger.domains.contains(Domain("youtube.com")!))
        #expect(stronger.domains.isStrictSuperset(of: scope.domains))
    }

    @Test("Commitment.strengthen updates the Scope generation in place")
    func commitmentStrengthen() throws {
        var commitment = Commitment(
            activatedAt: Date(timeIntervalSinceReferenceDate: 0),
            duration: CommitmentDuration.hours(2)!,
            scope: Scope.resolving(.groups(NonEmptySet(social.id)), from: websites)
        )
        try commitment.strengthen(byAdding: [Domain("youtube.com")!])
        #expect(commitment.scope.generation == 2)
        #expect(commitment.scope.domains.contains(Domain("youtube.com")!))
    }
}
