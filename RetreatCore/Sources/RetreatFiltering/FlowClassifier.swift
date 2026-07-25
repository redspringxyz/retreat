import Foundation
import RetreatCore

/// The provider's hot path: the current Scope's matcher, the short-lived name
/// associations, and the counters, behind one lock.
///
/// `NEFilterDataProvider` callbacks are synchronous and are not guaranteed to
/// arrive on one queue, so this is a lock rather than an actor — a flow
/// verdict cannot `await`. The lock is held only for a set probe and a small
/// dictionary update; the expensive part (building a ``DomainMatcher`` for a
/// new Scope generation) happens once per generation, not once per flow.
public final class FlowClassifier: @unchecked Sendable {
    private let lock = NSLock()

    private var matcher: DomainMatcher
    private var isEnforcing: Bool
    private var associations: NameAddressAssociations
    private var counters: FilterCounters

    public init(
        directive: EnforcementDirective? = nil,
        associationLimits: NameAddressAssociations.Limits = .init()
    ) {
        self.matcher = DomainMatcher(domains: directive?.scope?.domains ?? [])
        self.isEnforcing = directive?.isEnforcing ?? false
        self.associations = NameAddressAssociations(limits: associationLimits)
        var counters = FilterCounters()
        counters.scopeGeneration = directive?.generation ?? 0
        self.counters = counters
    }

    // MARK: - Scope

    /// Adopts a new directive from the daemon, rebuilding the matcher.
    ///
    /// Cheap enough to call on every file change and safe to call with a
    /// directive already in force. When the directive stops enforcing, the
    /// association table is emptied: a filter with nothing in Scope keeps no
    /// memory of the traffic it saw while it had something.
    public func adopt(_ directive: EnforcementDirective) {
        lock.withLock {
            matcher = DomainMatcher(domains: directive.scope?.domains ?? [])
            isEnforcing = directive.isEnforcing
            counters.scopeGeneration = directive.generation
            if !directive.isEnforcing {
                associations.removeAll()
                counters.associatedAddressCount = 0
            }
        }
    }

    /// The Scope generation currently in force.
    public var enforcedGeneration: Int {
        lock.withLock { counters.scopeGeneration }
    }

    // MARK: - Classification

    /// Classifies a brand-new flow, learning any name-to-address association
    /// it carries.
    public func classifyNewFlow(_ evidence: FlowEvidence, now: Date = Date())
        -> FlowClassification
    {
        lock.withLock {
            // A flow that names its own destination is the filter's only
            // source of associations: it is direct observation of this Mac's
            // own traffic, not a DNS record the filter went looking for.
            if let hostname = evidence.remoteHostname, let address = evidence.remoteAddress {
                associations.record(hostname: hostname, address: address, now: now)
                counters.associationsRecorded += 1
                counters.associatedAddressCount = associations.addressCount
            }
            return classifyLocked(evidence, now: now)
        }
    }

    /// Re-classifies a flow that was allowed under a peek window, now that
    /// more evidence may exist.
    ///
    /// This is the mechanism behind story 52's best-effort termination and
    /// behind a strengthened Scope reaching flows that were already open:
    /// a flow still under inspection is judged against the *current*
    /// generation and the associations learned since, and is denied on this
    /// read or write if it has become attributable.
    ///
    /// - Parameter bytesInspected: how much of the flow the provider has seen.
    ///   Once that passes the peek budget the flow is released, because a flow
    ///   that has not become attributable by then will not, and the
    ///   performance budget says stop paying.
    public func classifyInspectedFlow(
        _ evidence: FlowEvidence,
        bytesInspected: Int,
        now: Date = Date()
    ) -> FlowClassification {
        lock.withLock {
            let classification = classifyLocked(evidence, now: now)
            guard case .allowUnderInspection = classification.disposition else {
                return classification
            }
            guard bytesInspected >= EvidenceBoundedPolicy.inspectionPeekBytes else {
                return classification
            }
            counters.flowsHeldForInspection -= 1
            counters.flowsReleased += 1
            return FlowClassification(
                attribution: classification.attribution,
                disposition: .allowAndRelease
            )
        }
    }

    // MARK: - Diagnostics

    /// The counters as they stand. Counts and one generation number — never a
    /// domain, an address, or a flow (ADR 0011).
    public var diagnosticCounters: FilterCounters {
        lock.withLock { counters }
    }

    // MARK: - Plumbing

    private func classifyLocked(_ evidence: FlowEvidence, now: Date) -> FlowClassification {
        let classification = EvidenceBoundedPolicy.classify(
            evidence,
            matcher: matcher,
            associations: associations,
            scopeIsEnforcing: isEnforcing,
            now: now
        )
        counters.flowsClassified += 1
        switch classification.attribution {
        case .ambiguous: counters.ambiguousFlowsAllowed += 1
        case .unattributed: counters.unattributedFlowsAllowed += 1
        case .scoped, .unscoped: break
        }
        switch classification.disposition {
        case .drop: counters.flowsDropped += 1
        case .allowAndRelease: counters.flowsReleased += 1
        case .allowUnderInspection: counters.flowsHeldForInspection += 1
        }
        return classification
    }
}
