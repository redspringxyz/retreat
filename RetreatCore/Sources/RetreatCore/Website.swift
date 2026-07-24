import Foundation

/// A unique domain the user has added to Retreat, optionally assigned to one
/// or more Groups. A Website represents system-wide access to the entire
/// domain and its subdomains, regardless of which application initiates the
/// connection.
///
/// The domain is registrable-or-narrower: `reddit.com` or `old.reddit.com`,
/// never a bare public suffix like `com`. ``DomainNormalizer`` enforces that
/// property on input; the collection store (ticket 0002) enforces uniqueness.
public struct Website: Hashable, Sendable, Codable, Identifiable {
    public let domain: Domain

    /// The Groups this Website belongs to. Empty means ungrouped; an
    /// ungrouped Website is still included by the All Websites choice.
    public var groups: Set<Group.ID>

    /// A Website is identified by its domain — one collection, one Website
    /// per unique domain.
    public var id: Domain { domain }

    public init(domain: Domain, groups: Set<Group.ID> = []) {
        self.domain = domain
        self.groups = groups
    }
}
