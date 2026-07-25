import Foundation

/// A parsed Public Suffix List and the standard algorithm for computing the
/// public suffix and registrable domain of a hostname.
///
/// The embedded list (`Resources/public_suffix_list.dat`) is a point-in-time
/// copy of <https://publicsuffix.org/list/public_suffix_list.dat>:
///
/// - Fetched: 2026-07-24
/// - Upstream VERSION: `2026-07-23_18-24-27_UTC`
/// - Upstream COMMIT: `93b4eb174b2da9ee3f6effc363b579a96a65c93a`
///   (repository: <https://github.com/publicsuffix/list>)
/// - License: Mozilla Public License 2.0 (header retained in the file)
///
/// Update path: re-download the same URL, replace the resource file wholesale,
/// and update the three provenance lines above. The list only informs how
/// *input* is normalized into Websites; an active Scope holds already-resolved
/// domains, so updating the list never changes existing enforcement.
///
/// Both the ICANN and PRIVATE sections are used. That gives multi-tenant
/// hosts site-shaped boundaries (`myblog.github.io` is its own registrable
/// domain rather than being widened to `github.io`), at the cost of refusing
/// bare private suffixes themselves as Websites.
///
/// Matching is exact on labels after lowercasing. IDN rules are indexed both
/// in the Unicode form the list carries and in their IDNA (punycode) form,
/// matching ``DomainNormalizer``'s canonicalization of hosts to A-labels.
public struct PublicSuffixList: Sendable {
    /// Rules like `com` or `co.uk`.
    private let exactRules: Set<String>
    /// Parents of wildcard rules: `*.ck` is stored as `ck`.
    private let wildcardParents: Set<String>
    /// Exception rules: `!www.ck` is stored as `www.ck`.
    private let exceptionRules: Set<String>

    /// Parses the `public_suffix_list.dat` text format: one rule per line,
    /// `//` comments, blank lines ignored, rule ends at first whitespace.
    public init(rulesText: String) {
        var exact: Set<String> = []
        var wildcards: Set<String> = []
        var exceptions: Set<String> = []

        rulesText.enumerateLines { line, _ in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("//") else { return }
            let rule = trimmed.split(separator: " ", maxSplits: 1)[0].lowercased()
            if rule.hasPrefix("!") {
                Self.insert(String(rule.dropFirst()), into: &exceptions)
            } else if rule.hasPrefix("*.") {
                Self.insert(String(rule.dropFirst(2)), into: &wildcards)
            } else {
                Self.insert(rule, into: &exact)
            }
        }

        self.exactRules = exact
        self.wildcardParents = wildcards
        self.exceptionRules = exceptions
    }

    /// Indexes a rule under the form the list carries and, for IDN rules,
    /// under the ASCII (punycode) form as well — lookups happen after
    /// ``DomainNormalizer`` canonicalizes hosts into the ASCII namespace.
    private static func insert(_ rule: String, into set: inout Set<String>) {
        set.insert(rule)
        if !rule.allSatisfy(\.isASCII), let ascii = IDNA.asciiForm(of: rule) {
            set.insert(ascii)
        }
    }

    /// The list embedded in this package as a resource. Parsed once.
    public static let embedded: PublicSuffixList = {
        guard
            let url = Bundle.module.url(forResource: "public_suffix_list", withExtension: "dat"),
            let text = try? String(contentsOf: url, encoding: .utf8)
        else {
            fatalError("RetreatCore is missing its bundled public_suffix_list.dat resource")
        }
        return PublicSuffixList(rulesText: text)
    }()

    /// The public suffix of an already-normalized host (lowercase, no
    /// trailing dot). Per the PSL algorithm, a host with no matching rule
    /// falls under the prevailing `*` rule: its last label is the suffix.
    public func publicSuffix(ofNormalizedHost host: String) -> String {
        let labels = host.split(separator: ".").map(String.init)
        guard labels.count > 1 else { return host }

        for start in 0..<labels.count {
            let candidate = labels[start...].joined(separator: ".")
            if exceptionRules.contains(candidate) {
                return labels[(start + 1)...].joined(separator: ".")
            }
            if exactRules.contains(candidate) {
                return candidate
            }
            if start + 1 < labels.count,
                wildcardParents.contains(labels[(start + 1)...].joined(separator: "."))
            {
                return candidate
            }
        }
        return labels[labels.count - 1]
    }

    /// The registrable domain of an already-normalized host: the public
    /// suffix plus one more label. Returns `nil` when the host *is* a public
    /// suffix (e.g. `com`, `co.uk`, `github.io`) and therefore cannot be a
    /// single Website.
    public func registrableDomain(ofNormalizedHost host: String) -> String? {
        let suffix = publicSuffix(ofNormalizedHost: host)
        guard host != suffix else { return nil }
        let suffixLabelCount = suffix.split(separator: ".").count
        let labels = host.split(separator: ".")
        guard labels.count > suffixLabelCount else { return nil }
        return labels[(labels.count - suffixLabelCount - 1)...].joined(separator: ".")
    }
}
