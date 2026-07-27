import RetreatCore
import RetreatStorage
import Testing

@testable import Retreat

/// Stories 5–6: Retreat never silently broadens or narrows — a typed subdomain
/// raises the one question an add can raise, with the registrable domain as the
/// default. Everything else resolves directly.
@MainActor
struct PendingWebsiteAdditionTests {
    private let normalizer = DomainNormalizer()

    private func pending(
        _ input: String,
        existing: [String] = []
    ) throws -> PendingWebsiteAddition {
        PendingWebsiteAddition(
            input: input,
            normalization: try normalizer.normalize(input),
            existingDomains: Set(existing.compactMap(Domain.init))
        )
    }

    @Test func aPastedURLResolvesToItsRegistrableDomainWithNoQuestion() throws {
        let pending = try pending("https://www.reddit.com/r/all")

        #expect(!pending.offersSubdomainChoice)
        #expect(pending.resolvedDomain.name == "reddit.com")
    }

    @Test func aSubdomainOffersBothCandidatesWithRegistrableAsTheDefault() throws {
        let pending = try pending("old.reddit.com")

        #expect(pending.offersSubdomainChoice)
        #expect(pending.choice == .registrableDomain)
        #expect(pending.resolvedDomain.name == "reddit.com")
        #expect(pending.narrowCandidate?.name == "old.reddit.com")
        #expect(pending.questionTitle == "You typed **old.reddit.com** — a subdomain.")
        #expect(
            pending.candidateDetail(for: .registrableDomain)
                == "The whole site, including old.reddit.com. Usually what you want."
        )
        #expect(pending.candidateDetail(for: .narrowerSubdomain) == "Just this subdomain.")
    }

    @Test func keepingTheNarrowSubdomainChangesWhatWillBeSaved() throws {
        var pending = try pending("old.reddit.com")
        pending.choice = .narrowerSubdomain

        #expect(pending.resolvedDomain.name == "old.reddit.com")
        #expect(WebsiteMatching.of(pending.resolvedDomain) == .subdomainOnly)
    }

    /// A subdomain input can carry URL trappings too — the question still
    /// names the cleaned subdomain, and says it was pasted.
    @Test func aSubdomainPastedAsAURLAsksAboutTheCleanedName() throws {
        let pending = try pending("https://old.reddit.com/r/all")

        #expect(pending.offersSubdomainChoice)
        #expect(pending.questionTitle == "You pasted **old.reddit.com** — a subdomain.")
    }

    @Test func flagsACandidateTheCollectionAlreadyHas() throws {
        let pending = try pending("old.reddit.com", existing: ["reddit.com"])

        #expect(pending.resolvedDomainIsAlreadyInCollection)
        #expect(!pending.isAlreadyInCollection(Domain("old.reddit.com")!))
    }

    @Test func matchingClassifiesRegistrableAndNarrowerDomains() {
        #expect(WebsiteMatching.of(Domain("reddit.com")!) == .domainAndSubdomains)
        #expect(WebsiteMatching.of(Domain("news.ycombinator.com")!) == .subdomainOnly)
    }

    @Test func refusesABarePublicSuffixWithAUsableSuggestion() {
        #expect(
            AddWebsiteErrorCopy.message(for: .publicSuffixOnly("com"))
                == "“com” is a domain ending, not one website. Try a domain like example.com."
        )
    }

    @Test func explainsWhyAnIPAddressCannotBeAWebsite() {
        let message = AddWebsiteErrorCopy.message(for: .ipAddressUnsupported("127.0.0.1"))

        #expect(message.contains("by domain"))
        #expect(message.contains("Try the domain name instead"))
    }
}
