import Foundation
import RetreatCore

/// A plain-language account of what normalization did to the user's input, so
/// the transformation is *shown* rather than applied silently (ADR 0002,
/// story 5).
///
/// This describes; it never decides. ``RetreatCore/DomainNormalizer`` owns the
/// policy, and this type only reports the visible difference between what was
/// typed and what will be saved.
struct NormalizationSummary: Hashable, Sendable {
    /// One thing the input carried and the saved domain does not.
    enum RemovedPart: Hashable, Sendable {
        /// Literal syntax, shown in a code span: `https://`, `www.`.
        case literal(String)
        /// A part named in prose: "the path".
        case prose(String)

        var text: String {
            switch self {
            case .literal(let value), .prose(let value): value
            }
        }

        var markdown: String {
            switch self {
            case .literal(let value): "`\(value)`"
            case .prose(let value): value
            }
        }
    }

    /// What was dropped, in the order the sentence names it.
    let removedParts: [RemovedPart]

    /// Changes that are not removals, as finished sentences.
    let notes: [String]

    var isEmpty: Bool { removedParts.isEmpty && notes.isEmpty }

    var removedPartTexts: [String] { removedParts.map(\.text) }

    /// The whole account as markdown sentences, to render in order.
    var sentences: [String] {
        var result: [String] = []
        if !removedParts.isEmpty {
            result.append("Removed \(Self.list(removedParts.map(\.markdown))).")
        }
        result.append(contentsOf: notes)
        return result
    }

    /// Summarizes `input` against the domain that will actually be saved.
    static func summarizing(input: String, resolvedTo domain: Domain) -> NormalizationSummary {
        var scheme: RemovedPart?
        var strippedWWW: RemovedPart?
        var userInfo: RemovedPart?
        var port: RemovedPart?
        var path: RemovedPart?
        var trailingDot: RemovedPart?
        var notes: [String] = []

        var remainder = input.trimmingCharacters(in: .whitespacesAndNewlines)[...]

        if let separator = remainder.range(of: "://"),
            isPlausibleScheme(remainder[..<separator.lowerBound])
        {
            scheme = .literal("\(remainder[..<separator.lowerBound].lowercased())://")
            remainder = remainder[separator.upperBound...]
        }

        if let authorityEnd = remainder.firstIndex(where: { "/?#".contains($0) }) {
            path = .prose("the path")
            remainder = remainder[..<authorityEnd]
        }

        if let at = remainder.lastIndex(of: "@") {
            userInfo = .prose("the user name")
            remainder = remainder[remainder.index(after: at)...]
        }

        if let colon = remainder.lastIndex(of: ":") {
            let digits = remainder[remainder.index(after: colon)...]
            if !digits.isEmpty, digits.allSatisfy(\.isNumber) {
                port = .prose("the port")
                remainder = remainder[..<colon]
            }
        }

        var host = String(remainder)
        if host.hasSuffix(".") {
            trailingDot = .prose("the trailing dot")
            host.removeLast()
        }

        // Only report a `www.` the saved domain does not itself carry —
        // `www.ck`, whose registrable domain *is* `www.ck`, keeps its label.
        if host.lowercased().hasPrefix("www."), !domain.name.hasPrefix("www.") {
            strippedWWW = .literal("www.")
            host = String(host.dropFirst("www.".count))
        }

        if host != host.lowercased() {
            notes.append("Lowercased the name.")
            host = host.lowercased()
        }

        if !host.allSatisfy(\.isASCII) {
            notes.append(
                "Saved \(domain.name) — the punycode form of the name, which is what Retreat "
                    + "sees on the network."
            )
        }

        // A difference that survives all of the above means the normalizer
        // reduced a subdomain to its registrable domain. The sheet shows both
        // spellings side by side, so that needs no extra sentence here.
        return NormalizationSummary(
            removedParts: [scheme, strippedWWW, userInfo, port, path, trailingDot]
                .compactMap { $0 },
            notes: notes
        )
    }

    /// `"a"`, `"a and b"`, `"a, b, and c"`.
    static func list(_ items: [String]) -> String {
        switch items.count {
        case 0: ""
        case 1: items[0]
        case 2: "\(items[0]) and \(items[1])"
        default: items.dropLast().joined(separator: ", ") + ", and \(items[items.count - 1])"
        }
    }

    /// RFC 3986 scheme shape, so `google.com/r?u=https://x.com` is not read as
    /// having a scheme.
    private static func isPlausibleScheme(_ candidate: Substring) -> Bool {
        guard let first = candidate.first, first.isASCII, first.isLetter else { return false }
        return candidate.dropFirst().allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "-" || $0 == ".")
        }
    }
}
