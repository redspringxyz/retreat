import Foundation

/// The concrete set of Websites made unavailable by a Commitment.
///
/// A Scope is resolved from a ``CommitmentSelection`` when the Commitment
/// starts and is immutable with respect to later Website and Group edits
/// (ADR 0005). It may grow but never shrink while active: strengthening
/// produces a *new* generation whose domains are a verified strict superset
/// of the previous generation's (ADR 0004).
public struct Scope: Hashable, Sendable, Codable {
    /// Monotonically increasing generation number. The first Scope of a
    /// Commitment is generation 1; each strengthening increments it.
    public let generation: Int

    /// The domains in Scope. Matching is hierarchical — each domain covers
    /// itself and all of its subdomains; see ``DomainMatcher``.
    public let domains: Set<Domain>

    public init(generation: Int = 1, domains: Set<Domain>) {
        self.generation = generation
        self.domains = domains
    }

    /// Resolves a selection against the current Website collection into a
    /// first-generation Scope.
    public static func resolving(
        _ selection: CommitmentSelection,
        from websites: some Sequence<Website>
    ) -> Scope {
        Scope(generation: 1, domains: selection.resolvedDomains(from: websites))
    }

    /// Returns the next generation containing every current domain plus
    /// `additionalDomains`.
    ///
    /// Verifies the strict-superset rule: the result must contain every
    /// existing domain (guaranteed by construction) and at least one new one.
    /// Throws ``ScopeStrengtheningError/noAdditionalDomains`` when everything
    /// offered is already in Scope, so callers can tell the user rather than
    /// minting a generation that changes nothing.
    public func strengthened(byAdding additionalDomains: Set<Domain>) throws -> Scope {
        let union = domains.union(additionalDomains)
        guard union.count > domains.count, union.isStrictSuperset(of: domains) else {
            throw ScopeStrengtheningError.noAdditionalDomains
        }
        return Scope(generation: generation + 1, domains: union)
    }

    /// Strengthens by resolving a selection at the moment of strengthening
    /// (story 37): the chosen Groups resolve to concrete Websites *now*, so
    /// later collection edits still cannot alter the active Scope.
    public func strengthened(
        byResolving selection: CommitmentSelection,
        from websites: some Sequence<Website>
    ) throws -> Scope {
        try strengthened(byAdding: selection.resolvedDomains(from: websites))
    }

    /// True when `host` is covered by this Scope. Convenience for callers
    /// that don't hold a prebuilt ``DomainMatcher``; the filter's hot path
    /// should build one matcher per generation instead.
    public func covers(_ domain: Domain) -> Bool {
        domains.contains(where: domain.isWithin)
    }
}

public enum ScopeStrengtheningError: Error, Hashable, Sendable {
    /// Every offered domain is already in Scope; strengthening would not
    /// produce a strict superset.
    case noAdditionalDomains
}
