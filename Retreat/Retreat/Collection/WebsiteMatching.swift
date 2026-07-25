import RetreatCore

/// How a Website's domain matches, stated in the copy the user sees.
///
/// ADR 0002 makes matching hierarchical and the wireframe states it at the
/// point of truth — every Website row and every add-a-Website confirmation
/// says whether the Website covers a whole registrable domain or only a
/// narrower subdomain.
enum WebsiteMatching: Hashable, Sendable {
    /// A registrable domain: covers itself and every subdomain.
    case domainAndSubdomains
    /// An intentional narrower subdomain: covers only itself and below, never
    /// its parent or siblings (story 4).
    case subdomainOnly

    static func of(_ domain: Domain, using list: PublicSuffixList = .embedded) -> WebsiteMatching {
        let registrable = list.registrableDomain(ofNormalizedHost: domain.name)
        return registrable == domain.name ? .domainAndSubdomains : .subdomainOnly
    }

    /// The quiet line under a domain in the Website list.
    var rowDescription: String {
        switch self {
        case .domainAndSubdomains: "domain + all subdomains"
        case .subdomainOnly: "this subdomain only"
        }
    }

    /// The sentence stating matching semantics at the point of entry
    /// (ui-spec §7). Markdown: the covered range is emphasized.
    func entrySentence(for domain: Domain) -> String {
        switch self {
        case .domainAndSubdomains:
            "This Website covers **\(domain.name) and all its subdomains**."
        case .subdomainOnly:
            "This Website covers **\(domain.name) and its own subdomains** — not its parent "
                + "domain."
        }
    }
}
