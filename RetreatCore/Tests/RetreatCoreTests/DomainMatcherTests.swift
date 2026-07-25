import Foundation
import Testing

@testable import RetreatCore

@Suite("Hierarchical suffix matching (ADR 0002, stories 3–4)")
struct DomainMatcherTests {
    @Test("A domain matches itself and every subdomain")
    func parentMatchesSubdomains() {
        let matcher = DomainMatcher(domains: [Domain("reddit.com")!])
        #expect(matcher.matches(host: "reddit.com"))
        #expect(matcher.matches(host: "old.reddit.com"))
        #expect(matcher.matches(host: "a.b.c.reddit.com"))
        #expect(matcher.matches(host: "www.reddit.com"))
    }

    @Test("Label boundaries are respected — no partial-string matches")
    func labelBoundaries() {
        let matcher = DomainMatcher(domains: [Domain("reddit.com")!])
        #expect(!matcher.matches(host: "notreddit.com"))
        #expect(!matcher.matches(host: "areddit.com"))
        #expect(!matcher.matches(host: "reddit.com.evil.example"))
        #expect(!matcher.matches(host: "reddit.org"))
    }

    @Test("A narrower domain matches only itself and below — parent and siblings excluded")
    func siblingSubdomainExclusion() {
        let matcher = DomainMatcher(domains: [Domain("old.reddit.com")!])
        #expect(matcher.matches(host: "old.reddit.com"))
        #expect(matcher.matches(host: "deep.old.reddit.com"))
        #expect(!matcher.matches(host: "reddit.com"))
        #expect(!matcher.matches(host: "new.reddit.com"))
        #expect(!matcher.matches(host: "www.reddit.com"))
        #expect(!matcher.matches(host: "old.reddit.com.evil.example"))
    }

    @Test("Multiple domains in one matcher stay independent")
    func multipleDomains() {
        let matcher = DomainMatcher(domains: [
            Domain("reddit.com")!, Domain("news.ycombinator.com")!,
        ])
        #expect(matcher.matches(host: "old.reddit.com"))
        #expect(matcher.matches(host: "news.ycombinator.com"))
        #expect(!matcher.matches(host: "ycombinator.com"))
        #expect(!matcher.matches(host: "blog.ycombinator.com"))
    }

    @Test("Host case and trailing dot are tolerated")
    func hostNormalization() {
        let matcher = DomainMatcher(domains: [Domain("reddit.com")!])
        #expect(matcher.matches(host: "Old.REDDIT.com"))
        #expect(matcher.matches(host: "reddit.com."))
    }

    @Test("Empty matcher and empty host match nothing")
    func emptyCases() {
        let empty = DomainMatcher(domains: [Domain]())
        #expect(!empty.matches(host: "reddit.com"))
        let matcher = DomainMatcher(domains: [Domain("reddit.com")!])
        #expect(!matcher.matches(host: ""))
    }

    @Test("An IDN Website stored via normalization matches its punycode wire host")
    func idnWireHostMatching() throws {
        // Network flows carry A-labels (DNS, TLS SNI); the normalizer stores
        // the same form, so the wire host must match end to end.
        let domain = try DomainNormalizer().normalize("bücher.de").registrableDomain
        let matcher = DomainMatcher(domains: [domain])
        #expect(matcher.matches(host: "xn--bcher-kva.de"))
        #expect(matcher.matches(host: "www.xn--bcher-kva.de"))
        #expect(!matcher.matches(host: "xn--bcher-kva.example"))
    }

    @Test("Matcher built from a Scope covers exactly the Scope's domains")
    func scopeMatcher() {
        let scope = Scope(domains: [Domain("reddit.com")!, Domain("old.twitter.com")!])
        let matcher = DomainMatcher(scope: scope)
        #expect(matcher.matches(host: "sub.reddit.com"))
        #expect(matcher.matches(host: "old.twitter.com"))
        #expect(!matcher.matches(host: "twitter.com"))
    }
}
