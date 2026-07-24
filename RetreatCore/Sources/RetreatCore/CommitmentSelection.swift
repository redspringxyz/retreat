import Foundation

/// What the user chose when starting (or strengthening) a Commitment: the
/// explicit All Websites choice, or one or more Groups.
///
/// An empty choice is unrepresentable (ADR 0003). "Everything" is only ever
/// the explicit `.allWebsites` case, and `.groups` requires at least one
/// Group by construction.
public enum CommitmentSelection: Hashable, Sendable, Codable {
    /// Every Website in the collection, including ungrouped Websites.
    case allWebsites

    /// The union of one or more Groups: a Website is included when it belongs
    /// to any of them.
    case groups(NonEmptySet<Group.ID>)

    /// Resolves this choice against the current Website collection into the
    /// concrete set of domains a Scope would contain (ADR 0005). Resolution
    /// happens at activation or strengthening; later collection edits never
    /// affect a Scope already resolved.
    public func resolvedDomains(from websites: some Sequence<Website>) -> Set<Domain> {
        switch self {
        case .allWebsites:
            return Set(websites.map(\.domain))
        case .groups(let chosen):
            return Set(
                websites.lazy
                    .filter { !$0.groups.isDisjoint(with: chosen.elements) }
                    .map(\.domain)
            )
        }
    }
}
