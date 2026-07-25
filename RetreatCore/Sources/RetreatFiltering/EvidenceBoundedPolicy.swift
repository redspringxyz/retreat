import Foundation
import RetreatCore

/// The evidence-bounded classification rules, as a pure function of the
/// evidence, the Scope's matcher, and the associations observed so far.
///
/// Separated from ``FlowClassifier`` — which owns the mutable state, the lock,
/// and the counters — because these rules are the part that decides whether a
/// Commitment holds, and they must be provable without a live
/// `NEFilterDataProvider`.
public enum EvidenceBoundedPolicy {
    /// How much of a nameless flow the filter is willing to keep watching
    /// before it gives up and releases it.
    ///
    /// One TLS ClientHello's worth. A flow that has not become attributable by
    /// then will not become attributable by watching more of it, and the
    /// performance budget (≤5% throughput, allowed bulk traffic off the
    /// per-byte path) says stop paying.
    public static let inspectionPeekBytes = 4096

    /// What the evidence supports saying about this flow.
    public static func attribution(
        for evidence: FlowEvidence,
        matcher: DomainMatcher,
        associations: NameAddressAssociations,
        now: Date
    ) -> FlowAttribution {
        // Strongest evidence first: the flow named its own destination, so
        // there is nothing to infer. This is the path essentially all browser,
        // CLI and native-client traffic takes, and it is decided with one
        // right-to-left label walk (see `DomainMatcher`).
        if let hostname = evidence.remoteHostname {
            return matcher.matches(host: hostname) ? .scoped : .unscoped
        }

        // No name on the flow. The only honest inference left is an
        // association this process observed itself.
        guard let address = evidence.remoteAddress else { return .unattributed }
        let names = associations.names(for: address, now: now)
        guard !names.isEmpty else { return .unattributed }

        let scopedNames = names.filter { matcher.matches(host: $0) }
        if scopedNames.isEmpty { return .unscoped }

        // Every name seen for this address is in Scope, so dropping the flow
        // cannot take an unrelated Website with it. That is what "positively
        // attributed" means here.
        if scopedNames.count == names.count { return .scoped }

        // The address serves a scoped *and* an unscoped Website — a CDN, a
        // shared origin. Issue #15 resolves this deliberately: allow, rather
        // than cause unbounded collateral blocking. If a mandatory enforcement
        // test ever finds a Website in Scope reachable through this branch,
        // that rejects the architecture and needs an explicit ADR decision; it
        // is not something to quietly tighten here.
        return .ambiguous
    }

    /// What to do about an attribution.
    ///
    /// - Parameter scopeIsEnforcing: whether any Scope is in force at all.
    ///   With nothing in Scope there is nothing a later association could
    ///   attribute, so every flow is released immediately and the provider
    ///   costs the system nothing per byte.
    public static func disposition(
        for attribution: FlowAttribution,
        scopeIsEnforcing: Bool
    ) -> FlowDisposition {
        switch attribution {
        case .scoped:
            return .drop
        case .unscoped, .ambiguous:
            return .allowAndRelease
        case .unattributed:
            guard scopeIsEnforcing else { return .allowAndRelease }
            return .allowUnderInspection(peekBytes: inspectionPeekBytes)
        }
    }

    /// The whole decision for one flow.
    public static func classify(
        _ evidence: FlowEvidence,
        matcher: DomainMatcher,
        associations: NameAddressAssociations,
        scopeIsEnforcing: Bool,
        now: Date
    ) -> FlowClassification {
        let attribution = attribution(
            for: evidence,
            matcher: matcher,
            associations: associations,
            now: now
        )
        return FlowClassification(
            attribution: attribution,
            disposition: disposition(for: attribution, scopeIsEnforcing: scopeIsEnforcing)
        )
    }
}
