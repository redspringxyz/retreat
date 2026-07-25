import Foundation

/// A remote IP address, as the filter sees it on a flow.
///
/// Stored as its textual form because that is all the filter needs: addresses
/// are only ever used as *keys* for short-lived name associations, never
/// compared numerically, routed, or persisted (ADR 0011).
public struct FlowAddress: Hashable, Sendable, CustomStringConvertible {
    public let literal: String

    public init(_ literal: String) {
        // IPv6 zone identifiers ("fe80::1%en0") and any port suffix are noise
        // for association keying; two flows to the same host over different
        // interfaces are the same host.
        self.literal = String(literal.split(separator: "%", maxSplits: 1)[0]).lowercased()
    }

    public var description: String { literal }
}

/// Everything the content filter knows about one flow at the moment it must
/// decide (ticket 0005, issue #15's evidence-bounded attribution policy).
///
/// Deliberately a plain value: the classification rules are the part that has
/// to be provably right, and they must be testable without a live
/// `NEFilterDataProvider`. The `NEFilterFlow` adapter is in
/// ``FlowEvidence/init(flow:)``.
public struct FlowEvidence: Hashable, Sendable {
    /// The remote hostname, when the flow carries one. This is the strongest
    /// evidence available and the only kind that attributes a flow on its own.
    public let remoteHostname: String?

    /// The remote address, when the flow carries one. On its own this
    /// attributes nothing; it attributes a flow only through a name
    /// association the filter observed earlier in this process's lifetime.
    public let remoteAddress: FlowAddress?

    public init(remoteHostname: String? = nil, remoteAddress: FlowAddress? = nil) {
        // An empty hostname is not evidence, and treating it as one would make
        // "no name" look like "a name that matches nothing".
        self.remoteHostname = remoteHostname.flatMap { $0.isEmpty ? nil : $0 }
        self.remoteAddress = remoteAddress
    }
}
