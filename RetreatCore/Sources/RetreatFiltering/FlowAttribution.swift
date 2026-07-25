import Foundation

/// What the filter can honestly say about which Website a flow belongs to.
///
/// This is the vocabulary of issue #15's **evidence-bounded** policy. macOS
/// does not expose universal Website identity for every flow, and the product
/// spec preserves that as a hard validation gate rather than papering over it:
/// Retreat drops what it can *positively attribute* to the Scope and allows
/// everything else, instead of blocking on suspicion and taking unrelated
/// Websites down with it.
public enum FlowAttribution: Hashable, Sendable {
    /// Positively attributed to a Website in Scope — by the flow's own
    /// hostname, or by an observed name association where every name seen for
    /// the address is in Scope.
    case scoped

    /// Positively attributed, and not to anything in Scope.
    case unscoped

    /// Shared-infrastructure ambiguity: the address has been seen serving both
    /// a scoped and an unscoped name, so dropping it would take an unrelated
    /// Website down too. Allowed by policy, and counted.
    case ambiguous

    /// No name evidence at all. Allowed by policy, and counted.
    case unattributed
}

/// What the filter does with a flow.
public enum FlowDisposition: Hashable, Sendable {
    /// Drop it. The connection fails at the system level; there is no block
    /// page and no per-browser cooperation (ADR 0002).
    case drop

    /// Allow it and release it from further inspection, so the bytes never
    /// touch the provider again. Required by the performance budget in issue
    /// #15: "allowed bulk traffic must leave the per-byte provider path".
    case allowAndRelease

    /// Allow the bytes seen so far but stay attached, asking for a small
    /// outbound peek window, so a *later* association can still attribute —
    /// and drop — this flow.
    ///
    /// **A deliberate deviation from ticket 0005's wording**, which says
    /// allowed flows get `.allow()` verdicts that release them from further
    /// inspection. That is what happens to every flow that named its own
    /// destination — nearly all real traffic — and to every flow at all when
    /// nothing is in Scope, so the performance budget's actual requirement
    /// ("allowed bulk traffic must not remain on a per-byte provider path") is
    /// met. The exception is the narrow case the same ticket asks for in its
    /// story-52 item: a flow carrying no name evidence at all, opened while a
    /// Scope is in force. A client that resolved a name itself and then
    /// connected to a bare address gives the filter nothing to judge at
    /// `handleNewFlow` and everything to judge a moment later, once another
    /// flow names that address. Releasing it immediately turns that timing
    /// race into a permanent leak, and the "deny on next read/write" mechanism
    /// the ticket asks for has nothing left to act on.
    ///
    /// Bounded three ways: only nameless flows, only while a Scope is in
    /// force, and only until the peek window closes. Reverting it is one line
    /// in ``EvidenceBoundedPolicy/disposition(for:scopeIsEnforcing:)``.
    case allowUnderInspection(peekBytes: Int)

    public var isDrop: Bool { self == .drop }

    /// Whether this disposition takes the flow off the provider's per-byte
    /// path for good.
    public var releasesFromInspection: Bool { self == .allowAndRelease }
}

/// One flow's classification: the evidence-bounded verdict and the reason for
/// it, so diagnostics can count *why* without recording *what* (ADR 0011).
public struct FlowClassification: Hashable, Sendable {
    public let attribution: FlowAttribution
    public let disposition: FlowDisposition

    public init(attribution: FlowAttribution, disposition: FlowDisposition) {
        self.attribution = attribution
        self.disposition = disposition
    }
}
