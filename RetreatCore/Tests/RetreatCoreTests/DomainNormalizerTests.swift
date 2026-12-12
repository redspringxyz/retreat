import Foundation
import Testing

@testable import RetreatCore

@Suite("Domain normalization (ADR 0002)")
struct DomainNormalizerTests {
    let normalizer = DomainNormalizer()

    // MARK: Bare registrable input

    @Test("Bare registrable domain passes through untouched")
    func bareRegistrable() throws {
        let result = try normalizer.normalize("reddit.com")
        #expect(result == .alreadyRegistrable(Domain("reddit.com")!))
    }

    @Test("Multi-label public suffix: bbc.co.uk is already registrable")
    func multiLabelSuffixRegistrable() throws {
        let result = try normalizer.normalize("bbc.co.uk")
        #expect(result == .alreadyRegistrable(Domain("bbc.co.uk")!))
    }

    @Test("Cosmetic cleanup (case, trailing dot) still counts as already registrable")
    func cosmeticCleanup() throws {
        #expect(try normalizer.normalize("REDDIT.COM") == .alreadyRegistrable(Domain("reddit.com")!))
        #expect(try normalizer.normalize("reddit.com.") == .alreadyRegistrable(Domain("reddit.com")!))
        #expect(try normalizer.normalize("  reddit.com  ") == .alreadyRegistrable(Domain("reddit.com")!))
    }

    // MARK: URL and www input — visible transformation

    @Test("Full URL is normalized to the registrable domain, retaining the original for display")
    func fullURL() throws {
        let input = "https://www.reddit.com/r/all?sort=top#anchor"
        let result = try normalizer.normalize(input)
        #expect(
            result
                == .normalizedToRegistrable(registrable: Domain("reddit.com")!, original: input))
    }

    @Test("www hostname is normalized, not offered as a narrower subdomain")
    func wwwHostname() throws {
        let result = try normalizer.normalize("www.reddit.com")
        #expect(
            result
                == .normalizedToRegistrable(
                    registrable: Domain("reddit.com")!, original: "www.reddit.com"))
        #expect(result.narrowAlternative == nil)
    }

    @Test("Scheme-less URL with a path is treated as URL input")
    func schemelessPath() throws {
        let result = try normalizer.normalize("reddit.com/r/all")
        #expect(
            result
                == .normalizedToRegistrable(
                    registrable: Domain("reddit.com")!, original: "reddit.com/r/all"))
    }

    @Test("Ports and userinfo are stripped as URL trappings")
    func portAndUserinfo() throws {
        #expect(
            try normalizer.normalize("reddit.com:8080").registrableDomain == Domain("reddit.com")!)
        #expect(
            try normalizer.normalize("http://user:pass@reddit.com/x").registrableDomain
                == Domain("reddit.com")!)
    }

    @Test("A URL embedded in a scheme-less path or query cannot hijack host extraction")
    func embeddedURLDoesNotHijackHost() throws {
        #expect(
            try normalizer.normalize("google.com/redirect?url=https://reddit.com")
                .registrableDomain == Domain("google.com")!)
        #expect(
            try normalizer.normalize("example.com?next=https://evil.com")
                .registrableDomain == Domain("example.com")!)
    }

    @Test("A registrable domain whose first label is www is not hollowed out")
    func wwwIsTheRegistrableLabel() throws {
        let result = try normalizer.normalize("www.com")
        #expect(result == .alreadyRegistrable(Domain("www.com")!))
    }

    // MARK: Narrower subdomains — keep-narrow vs. use-registrable

    @Test("Narrower subdomain offers keep-narrow vs. use-registrable")
    func narrowerSubdomain() throws {
        let result = try normalizer.normalize("old.reddit.com")
        #expect(
            result
                == .narrowerSubdomain(
                    narrow: Domain("old.reddit.com")!, registrable: Domain("reddit.com")!))
        #expect(result.registrableDomain == Domain("reddit.com")!)
        #expect(result.narrowAlternative == Domain("old.reddit.com")!)
    }

    @Test("URL with a narrower host still surfaces the narrower choice")
    func narrowerSubdomainInURL() throws {
        let result = try normalizer.normalize("https://old.reddit.com/r/all")
        #expect(
            result
                == .narrowerSubdomain(
                    narrow: Domain("old.reddit.com")!, registrable: Domain("reddit.com")!))
    }

    @Test("www is stripped before judging narrowness")
    func wwwPlusNarrower() throws {
        let result = try normalizer.normalize("www.old.reddit.com")
        #expect(
            result
                == .narrowerSubdomain(
                    narrow: Domain("old.reddit.com")!, registrable: Domain("reddit.com")!))
    }

    @Test("Narrower subdomain under a multi-label public suffix")
    func narrowerUnderMultiLabelSuffix() throws {
        let result = try normalizer.normalize("news.bbc.co.uk")
        #expect(
            result
                == .narrowerSubdomain(
                    narrow: Domain("news.bbc.co.uk")!, registrable: Domain("bbc.co.uk")!))
    }

    @Test("Unknown TLD falls back to the prevailing wildcard rule")
    func unknownTLD() throws {
        #expect(
            try normalizer.normalize("example.zzznotatld")
                == .alreadyRegistrable(Domain("example.zzznotatld")!))
        #expect(
            try normalizer.normalize("sub.example.zzznotatld")
                == .narrowerSubdomain(
                    narrow: Domain("sub.example.zzznotatld")!,
                    registrable: Domain("example.zzznotatld")!))
    }

    @Test("PRIVATE-section suffixes give site-shaped boundaries")
    func privateSectionSuffix() throws {
        // github.io is a PRIVATE-section public suffix: each user site is its
        // own registrable domain, so input is not widened across tenants.
        let result = try normalizer.normalize("https://myblog.github.io/post/1")
        #expect(
            result
                == .normalizedToRegistrable(
                    registrable: Domain("myblog.github.io")!,
                    original: "https://myblog.github.io/post/1"))
    }

    // MARK: Internationalized domains — IDNA canonicalization

    @Test("Internationalized websites survive collection encoding without URL escapes")
    func idnRoundTrip() throws {
        for name in ["bücher.de", "КИНО.рф", "example.公司.香港"] {
            let domain = try normalizer.normalize(name).registrableDomain
            #expect(!domain.name.contains("%"))
            let data = try JSONEncoder().encode(domain)
            #expect(try JSONDecoder().decode(Domain.self, from: data) == domain)
        }
    }

    @Test("Unicode IDN input is visibly canonicalized to its punycode wire form")
    func idnCanonicalization() throws {
        #expect(
            try normalizer.normalize("bücher.de")
                == .normalizedToRegistrable(
                    registrable: Domain("xn--bcher-kva.de")!, original: "bücher.de"))
        #expect(
            try normalizer.normalize("https://www.bücher.de/katalog").registrableDomain
                == Domain("xn--bcher-kva.de")!)
    }

    @Test("Unicode and punycode input for the same site are one Website")
    func idnPunycodeEquivalence() throws {
        #expect(
            try normalizer.normalize("КИНО.рф").registrableDomain
                == normalizer.normalize("xn--h1adke.xn--p1ai").registrableDomain)
        #expect(
            try normalizer.normalize("xn--bcher-kva.de")
                == .alreadyRegistrable(Domain("xn--bcher-kva.de")!))
    }

    @Test("Unicode PSL rules still bound canonicalized hosts")
    func idnPublicSuffixRule() throws {
        // "公司.香港" is a multi-label Unicode PSL rule; the host is looked up
        // in punycode form after canonicalization.
        #expect(
            try normalizer.normalize("example.公司.香港").registrableDomain
                == Domain("example.xn--55qx5d.xn--j6w193g")!)
        #expect(throws: DomainNormalizationError.publicSuffixOnly("xn--55qx5d.xn--j6w193g")) {
            try normalizer.normalize("公司.香港")
        }
    }

    // MARK: Rejected input

    @Test("Empty and whitespace-only input is rejected")
    func emptyInput() {
        #expect(throws: DomainNormalizationError.emptyInput) {
            try normalizer.normalize("")
        }
        #expect(throws: DomainNormalizationError.emptyInput) {
            try normalizer.normalize("   \n")
        }
    }

    @Test("Public suffixes are rejected as too broad to be one Website")
    func publicSuffixOnly() {
        #expect(throws: DomainNormalizationError.publicSuffixOnly("com")) {
            try normalizer.normalize("com")
        }
        #expect(throws: DomainNormalizationError.publicSuffixOnly("co.uk")) {
            try normalizer.normalize("co.uk")
        }
        #expect(throws: DomainNormalizationError.publicSuffixOnly("github.io")) {
            try normalizer.normalize("github.io")
        }
    }

    @Test("Single-label hosts cannot be Websites")
    func singleLabel() {
        #expect(throws: DomainNormalizationError.publicSuffixOnly("localhost")) {
            try normalizer.normalize("localhost")
        }
    }

    @Test("IP addresses are rejected")
    func ipAddresses() {
        #expect(throws: DomainNormalizationError.ipAddressUnsupported("127.0.0.1")) {
            try normalizer.normalize("127.0.0.1")
        }
        #expect(throws: DomainNormalizationError.self) {
            try normalizer.normalize("[2001:db8::1]")
        }
        #expect(throws: DomainNormalizationError.self) {
            try normalizer.normalize("2001:db8::1")
        }
    }

    @Test("Syntactically broken hostnames are rejected")
    func brokenHostnames() {
        #expect(throws: DomainNormalizationError.self) {
            try normalizer.normalize("redd it.com")
        }
        #expect(throws: DomainNormalizationError.self) {
            try normalizer.normalize("reddit..com")
        }
        #expect(throws: DomainNormalizationError.self) {
            try normalizer.normalize("https://")
        }
        #expect(throws: DomainNormalizationError.self) {
            try normalizer.normalize("reddit.com:notaport")
        }
    }
}
