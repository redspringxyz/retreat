import Foundation
import RetreatCore
import RetreatStorage

/// A Website the user has entered but that has **not** been saved yet.
///
/// This is the whole point of ADR 0002's visible normalization: nothing enters
/// the collection until the user has seen the domain that will actually be
/// saved. Where the input names a narrower subdomain, both candidates are
/// offered with the registrable domain as the default suggestion — Retreat
/// never silently broadens or narrows (stories 5–6).
struct PendingWebsiteAddition: Hashable, Sendable, Identifiable {
    /// The trimmed input, kept verbatim so the transformation can be shown.
    let input: String

    let normalization: DomainNormalizationResult

    /// The user's pick. Starts at the ADR 0002 default: the registrable domain.
    var choice: SubdomainChoice = .registrableDomain

    /// Domains already in the collection, so the sheet can say when a candidate
    /// is one the user already has (a Website is a unique domain).
    let existingDomains: Set<Domain>

    var id: String { input }

    /// True when the input named a narrower subdomain and the keep-narrow vs.
    /// use-registrable choice must be offered.
    var offersSubdomainChoice: Bool { normalization.narrowAlternative != nil }

    var registrableCandidate: Domain { normalization.registrableDomain }

    var narrowCandidate: Domain? { normalization.narrowAlternative }

    /// The domain that will be saved if the user confirms right now.
    var resolvedDomain: Domain {
        switch choice {
        case .registrableDomain: registrableCandidate
        case .narrowerSubdomain: narrowCandidate ?? registrableCandidate
        }
    }

    var matching: WebsiteMatching { WebsiteMatching.of(resolvedDomain) }

    /// Markdown: matching semantics at the point of entry (ui-spec §7).
    var matchingSentence: String { matching.entrySentence(for: resolvedDomain) }

    var summary: NormalizationSummary {
        NormalizationSummary.summarizing(input: input, resolvedTo: resolvedDomain)
    }

    /// "You pasted" for something URL-shaped, "You typed" otherwise — the two
    /// headings the wireframe uses.
    var inputHeading: String {
        input.contains("://") || input.contains("/") ? "You pasted" : "You typed"
    }

    /// True when the input itself is exactly what will be saved, so there is no
    /// before/after to show. Even a difference in case counts as a change —
    /// nothing that alters the saved name goes unshown (ADR 0002).
    var inputIsUnchanged: Bool {
        input == resolvedDomain.name && !offersSubdomainChoice
    }

    var resolvedDomainIsAlreadyInCollection: Bool {
        existingDomains.contains(resolvedDomain)
    }

    func isAlreadyInCollection(_ domain: Domain) -> Bool {
        existingDomains.contains(domain)
    }

    /// Copy for one candidate row in the subdomain choice (Main Window wireframe, frame 3).
    func candidateDetail(for choice: SubdomainChoice) -> String {
        switch choice {
        case .registrableDomain:
            "The whole domain — covers \(registrableCandidate.name) and all its subdomains. "
                + "Suggested."
        case .narrowerSubdomain:
            "Just this subdomain — covers only "
                + "\(narrowCandidate?.name ?? registrableCandidate.name) and below."
        }
    }
}

/// Why an entered Website could not be resolved, in the user's words.
///
/// Calm and specific: nothing here scolds, and every message says what would
/// work instead.
enum AddWebsiteErrorCopy {
    static func message(for error: DomainNormalizationError) -> String {
        switch error {
        case .emptyInput:
            "Enter a Website address."
        case .noHost, .invalidHostname:
            "That doesn’t look like a Website address. Try a domain like example.com."
        case .ipAddressUnsupported:
            "A Website is a domain, so an IP address can’t be one. Try the domain name instead."
        case .publicSuffixOnly(let suffix):
            "“\(suffix)” is a domain ending, not one Website. Try a domain like example.\(suffix)."
        }
    }
}
