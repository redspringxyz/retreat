import RetreatCore

/// How a Website's domain matches (ADR 0002: hierarchical).
///
/// The user-facing statement of this lives in exactly one place — the
/// transient note at the moment of adding ("covers all subdomains") — rather
/// than as an ambient hint and a per-row subtitle (ux-overhaul wireframes).
enum WebsiteMatching: Hashable, Sendable {
    /// A registrable domain: covers itself and every subdomain.
    case domainAndSubdomains
    /// An intentional narrower subdomain: covers only itself and below, never
    /// its parent or siblings (story 4).
    case subdomainOnly

    static func of(_ domain: Domain) -> WebsiteMatching {
        let registrable = PublicSuffixList.embedded
            .registrableDomain(ofNormalizedHost: domain.name)
        return registrable == domain.name ? .domainAndSubdomains : .subdomainOnly
    }
}
