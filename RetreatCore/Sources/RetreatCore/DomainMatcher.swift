import Foundation

/// Hierarchical suffix matching over a fixed set of domains (ADR 0002): a
/// domain matches itself and every subdomain, and a narrower domain never
/// matches its parent or siblings (`old.reddit.com` covers
/// `deep.old.reddit.com` but not `new.reddit.com` or `reddit.com`).
///
/// This is the matcher the content-filter extension uses on its per-flow hot
/// path (ticket 0005). Build one matcher per Scope generation; lookups walk
/// the host's labels right-to-left with O(labels) set probes and no heap
/// allocation for already-lowercase hosts.
public struct DomainMatcher: Sendable {
    /// Backing storage for the substrings in `suffixes`. Kept alive for the
    /// matcher's lifetime.
    private let domainNames: [String]

    /// Every domain, as a full-range `Substring` of `domainNames`, so host
    /// suffix slices can be probed without materializing `String`s.
    private let suffixes: Set<Substring>

    public init(domains: some Sequence<Domain>) {
        let names = domains.map(\.name)
        self.domainNames = names
        self.suffixes = Set(names.map { $0[...] })
    }

    public init(scope: Scope) {
        self.init(domains: scope.domains)
    }

    /// True when `host` equals, or is a subdomain of, any domain in the set.
    ///
    /// The host may carry a trailing dot or uppercase ASCII (both handled
    /// here); it must not carry a scheme, port, or path.
    public func matches(host: String) -> Bool {
        guard !suffixes.isEmpty, !host.isEmpty else { return false }

        // Lowercasing allocates, so only pay for it when needed.
        let normalized = host.contains(where: { $0.isUppercase }) ? host.lowercased() : host

        var candidate = normalized[...]
        if candidate.hasSuffix(".") { candidate = candidate.dropLast() }

        while true {
            if suffixes.contains(candidate) { return true }
            guard let dot = candidate.firstIndex(of: ".") else { return false }
            candidate = candidate[candidate.index(after: dot)...]
        }
    }

    public func matches(_ domain: Domain) -> Bool {
        matches(host: domain.name)
    }
}
