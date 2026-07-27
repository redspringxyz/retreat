import Foundation
import RetreatCore
import RetreatStorage

/// A typed subdomain awaiting the one question an add can raise: the whole
/// site, or just this subdomain (ux-overhaul wireframes, "The subdomain
/// question — the only add that asks").
///
/// Every other input saves directly — URL cleanup happens silently, with the
/// transient row note showing the saved name, which keeps ADR 0002's
/// normalization visible without a modal toll booth. A narrower subdomain is
/// different: Retreat never silently broadens or narrows (stories 5–6), so the
/// two candidates are offered with the registrable domain as the default.
struct PendingWebsiteAddition: Hashable, Sendable, Identifiable {
    /// The trimmed input, kept verbatim so the note can show what changed.
    let input: String

    let normalization: DomainNormalizationResult

    /// The user's pick. Starts at the ADR 0002 default: the registrable domain.
    var choice: SubdomainChoice = .registrableDomain

    /// Domains already in the collection, so the question can say when a
    /// candidate is one the user already has (a Website is a unique domain).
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

    /// The question's one line, as markdown: what was typed, and that it is a
    /// subdomain.
    var questionTitle: String {
        let name = narrowCandidate?.name ?? registrableCandidate.name
        let verb = input.contains("://") || input.contains("/") ? "You pasted" : "You typed"
        return "\(verb) **\(name)** — a subdomain."
    }

    var resolvedDomainIsAlreadyInCollection: Bool {
        existingDomains.contains(resolvedDomain)
    }

    func isAlreadyInCollection(_ domain: Domain) -> Bool {
        existingDomains.contains(domain)
    }

    /// One candidate's hint (wireframes: two radio choices, five lines total).
    func candidateDetail(for choice: SubdomainChoice) -> String {
        switch choice {
        case .registrableDomain:
            "The whole site, including "
                + "\(narrowCandidate?.name ?? registrableCandidate.name). Usually what you want."
        case .narrowerSubdomain:
            "Just this subdomain."
        }
    }
}

/// Why an entered website could not be resolved, in the user's words.
///
/// Calm and specific: nothing here scolds, and every message says what would
/// work instead.
enum AddWebsiteErrorCopy {
    static func message(for error: DomainNormalizationError) -> String {
        switch error {
        case .emptyInput:
            "Enter a website address."
        case .noHost, .invalidHostname:
            "That doesn’t look like a website address. Try a domain like example.com."
        case .ipAddressUnsupported:
            "Retreat blocks websites by domain, so an IP address can’t be one. Try the domain "
                + "name instead."
        case .publicSuffixOnly(let suffix):
            "“\(suffix)” is a domain ending, not one website. Try a domain like example.\(suffix)."
        }
    }
}
