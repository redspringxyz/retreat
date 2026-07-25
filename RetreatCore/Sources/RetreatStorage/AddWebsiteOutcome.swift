import RetreatCore

/// What happened when a Website was added.
///
/// Re-adding an existing domain is a normal, successful interaction: the UI
/// selects and highlights the returned Website rather than showing an error
/// (story 2, ui-spec §7).
public enum AddWebsiteOutcome: Hashable, Sendable {
    case added(Website)
    case alreadyInCollection(Website)

    public var website: Website {
        switch self {
        case .added(let website), .alreadyInCollection(let website): website
        }
    }

    public var wasAlreadyInCollection: Bool {
        switch self {
        case .added: false
        case .alreadyInCollection: true
        }
    }
}

/// Which domain to take from a ``RetreatCore/DomainNormalizationResult`` that
/// offered a choice between the registrable domain and an intentional narrower
/// subdomain (ADR 0002, stories 4 and 6).
public enum SubdomainChoice: Hashable, Sendable {
    /// The ADR 0002 default: `old.reddit.com` becomes `reddit.com`.
    case registrableDomain
    /// Keep the narrower subdomain the user typed, matching only it and below.
    case narrowerSubdomain
}
