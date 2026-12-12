import Foundation
import NetworkExtension
import RetreatCore
import RetreatFiltering
import os

/// Retreat's enforcement mechanism: a firewall-grade socket-flow content
/// filter that drops connections positively attributed to the active Scope,
/// from every application on the Mac (ADR 0010, stories 47–49).
///
/// Deliberately thin. Everything that decides whether a Commitment holds — the
/// evidence-bounded attribution rules, the bounded name associations, the
/// bounded peek budget, the Scope delivery — lives in the `RetreatFiltering`
/// package and is covered by `swift test`. What is left here is the part that
/// can only be exercised by a signed, human-approved system extension:
/// translating `NEFilterFlow` into evidence and a ``FlowDisposition`` into a
/// `NEFilterVerdict`.
///
/// The provider holds **no** Commitment authority. It enforces what the daemon
/// publishes and has no way to shorten, weaken, or end a Commitment (ADR 0013).
/// The classifier and watcher synchronize internally. The only mutable
/// provider property is the watcher reference, guarded by `lock`.
final class FilterDataProvider: NEFilterDataProvider, @unchecked Sendable {
    private let classifier = FlowClassifier()
    private let log = Logger(subsystem: "com.redspring.Retreat.filter", category: "enforcement")

    private let lock = NSLock()
    private var watcher: EnforcementDirectiveWatcher?

    // MARK: - Lifecycle

    override func startFilter(completionHandler: @escaping @Sendable (Error?) -> Void) {
        // The Swift signature accepts `nil` settings, but macOS validates the
        // object on the receiving side and rejects nil ("Settings parameter is
        // not a NEFilterSettings object"), tearing the session down — so the
        // default must be spelled out. No rules and a default action of
        // "filter data" means every non-excluded flow reaches `handleNewFlow`,
        // which is what system-wide means (ADR 0010) — the provider decides
        // per flow rather than pre-declaring address rules it would have to
        // keep in step with DNS.
        apply(NEFilterSettings(rules: [], defaultAction: .filterData)) { [weak self] error in
            guard let self else { return completionHandler(error) }
            guard error == nil else { return completionHandler(error) }

            let classifier = self.classifier
            let log = self.log
            let watcher = EnforcementDirectiveWatcher { health in
                // A directive that could not be read leaves the last adopted
                // one in force (ADR 0018). Recorded as a reason code and
                // nothing else — never a domain, an address, or a flow.
                guard let reason = health.degradedReason else { return }
                log.error("enforcement degraded: \(reason.rawValue, privacy: .public)")
            } onChange: { directive in
                classifier.adopt(directive)
                // Counters and a generation number. Never a domain, an
                // address, or a flow (ADR 0011, stories 81 and 85).
                let revision = directive.publication?.revision ?? 0
                log.notice(
                    "adopted directive \(revision, privacy: .public) \(classifier.diagnosticCounters.description)"
                )
            }
            self.lock.withLock {
                self.watcher?.stop()
                self.watcher = watcher
                watcher.start()
            }
            completionHandler(nil)
        }
    }

    override func stopFilter(
        with reason: NEProviderStopReason,
        completionHandler: @escaping () -> Void
    ) {
        let watcher = lock.withLock {
            defer { self.watcher = nil }
            return self.watcher
        }
        watcher?.stop()
        log.notice(
            "filter stopped, reason \(reason.rawValue) \(self.classifier.diagnosticCounters.description)"
        )
        completionHandler()
    }

    // MARK: - Flows

    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        switch classifier.classifyNewFlow(FlowEvidence(flow: flow)).disposition {
        case .drop:
            // The connection fails at the system level. There is no block page
            // and no per-browser cooperation; Retreat's own surfaces explain
            // why (ADR 0002, stories 49–50).
            return .drop()
        case .allowAndRelease:
            return .allow()
        case .allowUnderInspection(let peekBytes):
            // Outbound only. The provider never reads flow contents — it
            // re-derives the same evidence from the flow — so an inbound peek
            // would buy no new evidence and cost a second per-byte path. The
            // client's first write is the moment there is still something to
            // act on.
            return .filterDataVerdict(
                withFilterInbound: false,
                peekInboundBytes: 0,
                filterOutbound: true,
                peekOutboundBytes: peekBytes
            )
        }
    }

    override func handleOutboundData(
        from flow: NEFilterFlow,
        readBytesStartOffset offset: Int,
        readBytes: Data
    ) -> NEFilterDataVerdict {
        verdict(for: flow, bytesInspected: offset + readBytes.count, passing: readBytes.count)
    }

    override func handleInboundData(
        from flow: NEFilterFlow,
        readBytesStartOffset offset: Int,
        readBytes: Data
    ) -> NEFilterDataVerdict {
        verdict(for: flow, bytesInspected: offset + readBytes.count, passing: readBytes.count)
    }

    /// The flow's data is finished in one direction. Judged, not waved
    /// through: a flow that became attributable while the filter was watching
    /// it must be dropped here too, and returning `.allow()` unconditionally
    /// would be a fail-open at exactly the last moment the provider can act.
    override func handleOutboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        finalVerdict(for: flow)
    }

    override func handleInboundDataComplete(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        finalVerdict(for: flow)
    }

    private func finalVerdict(for flow: NEFilterFlow) -> NEFilterDataVerdict {
        // The peek window is over either way, so ask for the classification
        // that releases anything still unattributed.
        verdict(for: flow, bytesInspected: EvidenceBoundedPolicy.inspectionPeekBytes)
    }

    /// Re-judges a flow that is still under inspection against the Scope in
    /// force *now*.
    ///
    /// This is story 52's best-effort half inside the provider: a flow the
    /// filter is still attached to is denied on this read or write once it
    /// becomes attributable — because the Scope was strengthened, or because a
    /// name association arrived after the flow started. What it cannot reach
    /// is a flow already released from inspection; macOS offers no way to
    /// reclaim one, and that residual gap is flagged for the physical-Mac
    /// enforcement proofs in issues #10–#13.
    private func verdict(for flow: NEFilterFlow, bytesInspected: Int, passing: Int = 0)
        -> NEFilterDataVerdict
    {
        let classification = classifier.classifyInspectedFlow(
            FlowEvidence(flow: flow),
            bytesInspected: bytesInspected
        )
        switch classification.disposition {
        case .drop:
            return .drop()
        case .allowAndRelease:
            return .allow()
        case .allowUnderInspection(let peekBytes):
            // The offset counts earlier callbacks. Only this buffer remains
            // to pass and only the unspent portion of the budget to peek.
            return NEFilterDataVerdict(
                passBytes: passing, peekBytes: max(0, peekBytes - bytesInspected))
        }
    }
}
