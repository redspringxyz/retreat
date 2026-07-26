import RetreatCore
import RetreatStorage
import Testing

@testable import Retreat

/// Stories 5–6: the normalization is visible before saving, and Retreat never
/// silently broadens or narrows — the registrable domain is only the *default*
/// suggestion.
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

    @Test func aPastedURLResolvesToItsRegistrableDomainAndSaysSo() throws {
        let pending = try pending("https://www.reddit.com/r/all")

        #expect(!pending.offersSubdomainChoice)
        #expect(pending.resolvedDomain.name == "reddit.com")
        #expect(pending.inputHeading == "You pasted")
        #expect(!pending.inputIsUnchanged)
        #expect(
            pending.matchingSentence
                == "This Website covers **reddit.com and all its subdomains**."
        )
        #expect(pending.summary.sentences == ["Removed `https://`, `www.`, and the path."])
    }

    @Test func aBareDomainNeedsNoBeforeAndAfter() throws {
        let pending = try pending("reddit.com")

        #expect(pending.inputHeading == "You typed")
        #expect(pending.inputIsUnchanged)
        #expect(pending.summary.isEmpty)
        #expect(pending.resolvedDomain.name == "reddit.com")
    }

    @Test func aSubdomainOffersBothCandidatesWithRegistrableAsTheDefault() throws {
        let pending = try pending("old.reddit.com")

        #expect(pending.offersSubdomainChoice)
        #expect(pending.choice == .registrableDomain)
        #expect(pending.resolvedDomain.name == "reddit.com")
        #expect(pending.narrowCandidate?.name == "old.reddit.com")
        #expect(
            pending.candidateDetail(for: .registrableDomain)
                == "The whole domain — covers reddit.com and all its subdomains. Suggested."
        )
        #expect(
            pending.candidateDetail(for: .narrowerSubdomain)
                == "Just this subdomain — covers only old.reddit.com and below."
        )
    }

    @Test func keepingTheNarrowSubdomainChangesWhatWillBeSavedAndWhatItCovers() throws {
        var pending = try pending("old.reddit.com")
        pending.choice = .narrowerSubdomain

        #expect(pending.resolvedDomain.name == "old.reddit.com")
        #expect(pending.matching == .subdomainOnly)
        #expect(
            pending.matchingSentence
                == "This Website covers **old.reddit.com and its own subdomains** — not its "
                + "parent domain."
        )
    }

    /// A subdomain input can carry URL trappings too. Offering the choice must
    /// not swallow the removals — both are part of one visible transformation.
    @Test func aSubdomainPastedAsAURLStillReportsWhatWasRemoved() throws {
        let pending = try pending("https://old.reddit.com/r/all")

        #expect(pending.offersSubdomainChoice)
        #expect(pending.summary.removedPartTexts == ["https://", "the path"])
    }

    @Test func flagsACandidateTheCollectionAlreadyHas() throws {
        let pending = try pending("old.reddit.com", existing: ["reddit.com"])

        #expect(pending.resolvedDomainIsAlreadyInCollection)
        #expect(!pending.isAlreadyInCollection(Domain("old.reddit.com")!))
    }

    @Test func matchingDescriptionsMatchTheWireframeRows() {
        #expect(WebsiteMatching.of(Domain("reddit.com")!) == .domainAndSubdomains)
        #expect(WebsiteMatching.of(Domain("news.ycombinator.com")!) == .subdomainOnly)
        #expect(WebsiteMatching.domainAndSubdomains.rowDescription == "domain + all subdomains")
        #expect(WebsiteMatching.subdomainOnly.rowDescription == "this subdomain only")
    }

    @Test func refusesABarePublicSuffixWithAUsableSuggestion() {
        #expect(
            AddWebsiteErrorCopy.message(for: .publicSuffixOnly("com"))
                == "“com” is a domain ending, not one Website. Try a domain like example.com."
        )
    }

    @Test func explainsWhyAnIPAddressCannotBeAWebsite() {
        let message = AddWebsiteErrorCopy.message(for: .ipAddressUnsupported("127.0.0.1"))

        #expect(message.contains("A Website is a domain"))
    }
}
