import Foundation

/// Turns free-form user input — a bare domain, a full URL, a `www.` hostname —
/// into a normalized Website domain (ADR 0002).
///
/// The result distinguishes the three interaction shapes the UI must render
/// (ticket 0008) so presentation never re-derives policy:
///
/// - ``DomainNormalizationResult/alreadyRegistrable(_:)`` — save as-is.
/// - ``DomainNormalizationResult/normalizedToRegistrable(registrable:original:)``
///   — show the visible transformation (e.g. `https://www.reddit.com/r/all` →
///   `reddit.com`) before saving.
/// - ``DomainNormalizationResult/narrowerSubdomain(narrow:registrable:)`` —
///   offer the choice between keeping the intentional narrower subdomain and
///   using the registrable domain. Per ADR 0002 the registrable domain is the
///   default; keeping the narrower subdomain is the deliberate opt-in.
public struct DomainNormalizer: Sendable {
    private let publicSuffixList: PublicSuffixList

    public init(publicSuffixList: PublicSuffixList = .embedded) {
        self.publicSuffixList = publicSuffixList
    }

    public func normalize(_ input: String) throws -> DomainNormalizationResult {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw DomainNormalizationError.emptyInput }

        var hadURLTrappings = false

        // Anything after "://" is the URL's authority + rest; without a
        // scheme the whole input is treated the same way. Only a leading
        // RFC 3986 scheme counts — otherwise an input whose path or query
        // embeds a URL ("google.com/redirect?url=https://reddit.com") would
        // have its host extracted from the embedded URL.
        var remainder = trimmed[...]
        if let schemeSeparator = remainder.range(of: "://"),
            Self.isValidScheme(remainder[..<schemeSeparator.lowerBound])
        {
            hadURLTrappings = true
            remainder = remainder[schemeSeparator.upperBound...]
        }

        // The authority ends at the first path/query/fragment delimiter.
        if let authorityEnd = remainder.firstIndex(where: { "/?#".contains($0) }) {
            hadURLTrappings = true
            remainder = remainder[..<authorityEnd]
        }

        // Drop userinfo ("user:pass@host").
        if let at = remainder.lastIndex(of: "@") {
            hadURLTrappings = true
            remainder = remainder[remainder.index(after: at)...]
        }

        // Bracketed IPv6 literal, or a bare one (more than one colon).
        if remainder.hasPrefix("[") || remainder.filter({ $0 == ":" }).count > 1 {
            throw DomainNormalizationError.ipAddressUnsupported(String(remainder))
        }

        // Drop a port.
        if let colon = remainder.lastIndex(of: ":") {
            let port = remainder[remainder.index(after: colon)...]
            guard !port.isEmpty, port.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                throw DomainNormalizationError.invalidHostname(String(remainder))
            }
            hadURLTrappings = true
            remainder = remainder[..<colon]
        }

        guard !remainder.isEmpty else { throw DomainNormalizationError.noHost }

        var host = remainder.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty else { throw DomainNormalizationError.noHost }

        guard Domain(host) != nil else {
            throw DomainNormalizationError.invalidHostname(host)
        }

        // Canonicalize to the ASCII (punycode) form (UTS #46). Network flows
        // carry A-labels (DNS, TLS SNI), so a Website must be stored in the
        // namespace the filter's matcher sees on the wire: "bücher.de" and
        // "xn--bcher-kva.de" are one Website.
        var wasIDNAEncoded = false
        if !host.allSatisfy(\.isASCII) {
            guard let ascii = IDNA.asciiForm(of: host) else {
                throw DomainNormalizationError.invalidHostname(host)
            }
            wasIDNAEncoded = true
            host = ascii
        }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)

        // IPv4 literal: every label numeric. Checked after IDNA so digits
        // that UTS #46 maps to ASCII (e.g. fullwidth "１２７") are caught too.
        if labels.allSatisfy({ !$0.isEmpty && $0.allSatisfy({ $0.isASCII && $0.isNumber }) }) {
            throw DomainNormalizationError.ipAddressUnsupported(host)
        }

        guard let registrableName = publicSuffixList.registrableDomain(ofNormalizedHost: host)
        else {
            throw DomainNormalizationError.publicSuffixOnly(host)
        }
        let registrable = Domain(unchecked: registrableName)
        let registrableLabelCount = registrable.labels.count

        // "www." labels are treated as noise, not as an intentional narrower
        // subdomain — but only above the registrable domain, so a host like
        // "www.com" (whose registrable domain *is* www.com) survives intact.
        var effectiveHost = host
        var strippedWWW = false
        while effectiveHost.split(separator: ".").count > registrableLabelCount,
            effectiveHost.hasPrefix("www.")
        {
            effectiveHost = String(effectiveHost.dropFirst("www.".count))
            strippedWWW = true
        }

        if effectiveHost == registrable.name {
            if hadURLTrappings || strippedWWW || wasIDNAEncoded {
                return .normalizedToRegistrable(registrable: registrable, original: trimmed)
            }
            return .alreadyRegistrable(registrable)
        }
        return .narrowerSubdomain(
            narrow: Domain(unchecked: effectiveHost),
            registrable: registrable
        )
    }

    /// RFC 3986 scheme: ALPHA *( ALPHA / DIGIT / "+" / "-" / "." ).
    private static func isValidScheme(_ candidate: Substring) -> Bool {
        guard let first = candidate.first, first.isASCII, first.isLetter else { return false }
        return candidate.dropFirst().allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".")
        }
    }
}

/// See ``DomainNormalizer`` for how the UI should render each case.
public enum DomainNormalizationResult: Hashable, Sendable {
    /// The input was already the registrable domain (modulo cosmetic cleanup
    /// like case or a trailing dot). No interaction needed.
    case alreadyRegistrable(Domain)

    /// The input was a URL, `www.` hostname, or Unicode (IDN) hostname that
    /// reduces to its registrable domain. `original` is the (trimmed) input,
    /// kept so the UI can show the visible transformation.
    case normalizedToRegistrable(registrable: Domain, original: String)

    /// The host is a narrower subdomain of its registrable domain. The UI
    /// offers use-registrable (default) vs. keep-narrow; a kept narrower
    /// subdomain matches only itself and below (stories 4, 6).
    case narrowerSubdomain(narrow: Domain, registrable: Domain)

    /// The domain the ADR 0002 default resolves to: the registrable domain in
    /// every case. `narrowAlternative` is non-nil only when keep-narrow is a
    /// choice the UI must offer.
    public var registrableDomain: Domain {
        switch self {
        case .alreadyRegistrable(let domain): domain
        case .normalizedToRegistrable(let registrable, _): registrable
        case .narrowerSubdomain(_, let registrable): registrable
        }
    }

    /// The intentional narrower subdomain on offer, when there is one.
    public var narrowAlternative: Domain? {
        switch self {
        case .narrowerSubdomain(let narrow, _): narrow
        case .alreadyRegistrable, .normalizedToRegistrable: nil
        }
    }
}

public enum DomainNormalizationError: Error, Hashable, Sendable {
    case emptyInput
    /// No hostname could be extracted from the input.
    case noHost
    /// A hostname was extracted but is not syntactically valid.
    case invalidHostname(String)
    /// IP addresses cannot be Websites; a Website is a domain (ADR 0002).
    case ipAddressUnsupported(String)
    /// The input is a public suffix (e.g. `com`, `co.uk`, `github.io`) —
    /// too broad to be a single Website.
    case publicSuffixOnly(String)
}
