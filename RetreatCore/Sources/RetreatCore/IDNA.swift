import Foundation

/// IDNA (UTS #46) canonicalization to the ASCII ("A-label"/punycode) form,
/// via Foundation's URL host parser, which performs the full mapping — case
/// folding, normalization, punycode encoding — on the platforms this package
/// supports (macOS 15+).
enum IDNA {
    /// The ASCII form of `host` (e.g. `bücher.de` → `xn--bcher-kva.de`), or
    /// `nil` when the host cannot be IDNA-encoded. ASCII hosts pass through
    /// unchanged. `host` must not carry a scheme, port, path, or userinfo.
    static func asciiForm(of host: String) -> String? {
        // URL.host() can return UTF-8 percent escapes on macOS 26. Those
        // cannot match DNS names or survive Domain's decoding checks.
        var components = URLComponents()
        components.scheme = "https"
        components.host = host
        guard let ascii = components.encodedHost, ascii.utf8.allSatisfy({ $0 < 128 }),
            let domain = Domain(ascii)
        else { return nil }
        return domain.name
    }
}
