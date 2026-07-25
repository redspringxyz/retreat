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
        // The scheme and slash are scaffolding to reach the host parser,
        // which rejects hosts containing characters invalid in a hostname.
        URL(string: "http://\(host)/")?.host()
    }
}
