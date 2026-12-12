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
    private var scopeMatcher: DomainMatcher
    private var isEnforcing: Bool
    private var associations: NameAddressAssociations
    private var counters: FilterCounters

    /// The Commitment's Scope, kept apart from the matcher so an expiring
    /// validation probe can be dropped out of the matcher without the daemon
    /// republishing anything.
    private var scopeDomains: Set<Domain>

    /// Ticket 0007's ephemeral validation probe, while one is lent. `nil` in every
    /// ordinary moment of a Commitment's life, which is why the hot path pays
    /// only an optional check for it.
    private var probe: ValidationProbe?
    private var probeDeadline: TimeInterval?
    private var scopeDeadline: TimeInterval?
    private var revision: UInt64?
    private let continuousSeconds: @Sendable () -> TimeInterval

    public init(
        directive: EnforcementDirective? = nil,
        associationLimits: NameAddressAssociations.Limits = .init(),
        now: Date = Date(),
        continuousSeconds: @escaping @Sendable () -> TimeInterval = { BootClock.continuousSeconds }
    ) {
        self.continuousSeconds = continuousSeconds
        self.scopeDomains = []
        self.matcher = DomainMatcher(domains: [])
        self.scopeMatcher = matcher
        self.isEnforcing = false
        self.associations = NameAddressAssociations(limits: associationLimits)
        self.counters = FilterCounters()
        if let directive { adopt(directive, now: now) }
    }

    // MARK: - Scope

    /// Adopts a new directive from the daemon, rebuilding the matcher.
    ///
    /// Cheap enough to call on every file change and safe to call with a
    /// directive already in force. When the directive stops enforcing, the
    /// association table is emptied: a filter with nothing in Scope keeps no
    /// memory of the traffic it saw while it had something.
    public func adopt(_ directive: EnforcementDirective, now: Date = Date()) {
        lock.withLock {
            let publication = directive.publication
            if let revision, (publication?.revision ?? 0) <= revision { return }
            revision = publication?.revision
            let seconds = continuousSeconds()
            scopeDomains = directive.scope?.domains ?? []
            scopeDeadline = directive.scope.map { _ in
                publication?.scopeDeadline(bootID: BootClock.bootID, now: seconds)
                    ?? (seconds + 24 * 3600)
            }
            probe = directive.validation
            probeDeadline = probe.map { _ in
                (publication?.publishedContinuousSeconds ?? seconds)
                    + ValidationProbe.maximumDuration
            }
            counters.scopeGeneration = directive.generation
            rebuildLocked(at: now, seconds: seconds)
        }
    }

    /// Only deadline crossings mutate the matcher between publications.
    private func expireLocked(at now: Date) {
        guard probe != nil || scopeDeadline != nil else { return }
        let seconds = continuousSeconds()
        if seconds >= (scopeDeadline ?? .infinity) || seconds >= (probeDeadline ?? .infinity)
            || probe?.hasExpired(at: now) == true
        {
            rebuildLocked(at: now, seconds: seconds)
        }
    }

    private func rebuildLocked(at now: Date, seconds: TimeInterval) {
        if let scopeDeadline, seconds >= scopeDeadline {
            self.scopeDeadline = nil
            scopeDomains.removeAll()
            counters.scopeGeneration = 0
        }
        if probe?.hasExpired(at: now) == true || seconds >= (probeDeadline ?? .infinity) {
            probe = nil
            probeDeadline = nil
        }
        var domains = scopeDomains
        if let probe { domains.insert(probe.domain) }
        matcher = DomainMatcher(domains: domains)
        scopeMatcher = probe == nil ? matcher : DomainMatcher(domains: scopeDomains)
        isEnforcing = !domains.isEmpty

        // A filter with nothing to enforce keeps no memory of the traffic it
        // saw while it had something (ADR 0011). True however it got here — a
        // Commitment that ended, or a validation probe that expired with no
        // Scope behind it.
        if !isEnforcing {
            associations.removeAll()
            counters.associatedAddressCount = 0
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
            expireLocked(at: now)
            if isEnforcing, let hostname = evidence.remoteHostname,
                let address = evidence.remoteAddress
            {
                associations.record(hostname: hostname, address: address, now: now)
                counters.associationsRecorded += 1
                counters.associatedAddressCount = associations.addressCount
            }
            let classification = classifyLocked(evidence, now: now)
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

    /// Re-judges a flow that was allowed under a peek window, now that more
    /// evidence may exist.
    ///
    /// A flow still under inspection is judged against the Scope in force
    /// *now* and the associations learned since it started, so it is denied on
    /// this read or write if it has become attributable — because the Scope was
    /// strengthened, or because a later flow named the address this one only
    /// had a number for.
    ///
    /// **What this does not do.** It cannot reach a flow already released from
    /// inspection, and a flow that started while nothing was in Scope was
    /// released immediately, so this is *not* a way to catch connections that
    /// predate a Commitment. That is story 52's residual gap; see
    /// `docs/enforcement/network-extension.md`.
    ///
    /// Counts only *transitions*, so the counters stay per-flow rather than
    /// per-callback: a flow that is still held is not re-counted as held, and
    /// `ambiguousFlowsAllowed` — the number issue #15's architecture-rejection
    /// case is read from — is not inflated by a chatty connection.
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
            expireLocked(at: now)
            let classification = classifyLocked(evidence, now: now)

            switch classification.disposition {
            case .drop:
                releaseFromInspectionLocked()
                counters.flowsDropped += 1
                return classification
            case .allowAndRelease:
                releaseFromInspectionLocked()
                counters.flowsReleased += 1
                return classification
            case .allowUnderInspection:
                guard bytesInspected >= EvidenceBoundedPolicy.inspectionPeekBytes else {
                    return classification
                }
                releaseFromInspectionLocked()
                counters.flowsReleased += 1
                return FlowClassification(
                    attribution: classification.attribution,
                    disposition: .allowAndRelease
                )
            }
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
        return EvidenceBoundedPolicy.classify(
            evidence,
            // A diagnostic drop must be attributable to the synthetic name.
            // Never use a probe to block a nameless flow on shared hosting.
            matcher: evidence.remoteHostname == nil ? scopeMatcher : matcher,
            associations: associations,
            scopeIsEnforcing: isEnforcing,
            now: now
        )
    }

    /// Records that one flow left the peek window, clamped at zero so a
    /// callback for a flow that was never held cannot drive the gauge
    /// negative.
    private func releaseFromInspectionLocked() {
        counters.flowsHeldForInspection = max(0, counters.flowsHeldForInspection - 1)
    }
}
