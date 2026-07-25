import Foundation

/// A normalized DNS domain name: lowercase labels joined by dots, no scheme,
/// path, port, or trailing dot.
///
/// `Domain` guarantees syntactic hygiene only. The guarantee that a domain is
/// registrable-or-narrower (never a bare public suffix, never an IP address)
/// comes from ``DomainNormalizer``, which is the only intended producer of
/// domains that enter a Website collection or a Scope.
public struct Domain: Hashable, Sendable, CustomStringConvertible, Comparable {
    /// The normalized name, e.g. `"reddit.com"` or `"old.reddit.com"`.
    public let name: String

    /// Creates a domain from a string, applying only cosmetic cleanup
    /// (lowercasing, removing one trailing dot). Returns `nil` when the string
    /// is not a plausible hostname: empty, has empty labels, or contains
    /// separator/whitespace characters that can never appear in a hostname.
    public init?(_ name: String) {
        var cleaned = name.lowercased()
        if cleaned.hasSuffix(".") { cleaned.removeLast() }
        guard !cleaned.isEmpty else { return nil }
        let labels = cleaned.split(separator: ".", omittingEmptySubsequences: false)
        for label in labels {
            guard !label.isEmpty, label.allSatisfy(Self.isAllowedInLabel) else { return nil }
        }
        self.name = cleaned
    }

    /// Trusted initializer for values already produced by normalization or
    /// parsing inside this module.
    init(unchecked name: String) {
        self.name = name
    }

    private static func isAllowedInLabel(_ character: Character) -> Bool {
        if character.isWhitespace { return false }
        // Characters that delimit URL components or are otherwise impossible
        // in a hostname label. Non-ASCII letters are allowed so a directly
        // typed internationalized domain is not rejected; ``DomainNormalizer``
        // canonicalizes those to their punycode (A-label) form before they
        // enter a Website collection or a Scope.
        return !"/\\?#@:[]\"'<>,;=&%+!*()".contains(character)
    }

    /// The dot-separated labels, leftmost first.
    public var labels: [Substring] {
        name.split(separator: ".")
    }

    /// True when this domain equals `other` or is a subdomain of it.
    /// `old.reddit.com` is within `reddit.com`; `reddit.com` is not within
    /// `old.reddit.com`, and `notreddit.com` is not within `reddit.com`.
    public func isWithin(_ other: Domain) -> Bool {
        name == other.name || name.hasSuffix("." + other.name)
    }

    public var description: String { name }

    public static func < (lhs: Domain, rhs: Domain) -> Bool {
        lhs.name < rhs.name
    }
}

extension Domain: Codable {
    public init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let domain = Domain(raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Not a valid domain name: \(raw)"
            )
        }
        self = domain
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(name)
    }
}
