import Foundation

/// The filter's entire diagnostic surface: counters and one generation number.
///
/// ADR 0011 and stories 81 and 85 draw the line here. Retreat may keep enough
/// to investigate an enforcement failure, and nothing that could become a
/// record of where the user has been — so this type holds no domain, no
/// hostname, no address, no timestamp of any individual flow, and no
/// identifier that could be joined back to one. Its `description` is what a
/// diagnostic log line is allowed to contain, and
/// `FilterDiagnosticsPrivacyTests` fails if a domain ever appears in it.
public struct FilterCounters: Hashable, Sendable {
    /// The Scope generation currently being enforced; 0 when nothing is.
    public var scopeGeneration: Int = 0

    /// New flows classified since the provider started. Re-judging a flow that
    /// is still under its peek window does not count again, so every counter
    /// here is per flow rather than per callback.
    public var flowsClassified: Int = 0

    /// Flows dropped because they were positively attributed to the Scope.
    public var flowsDropped: Int = 0

    /// Flows allowed and released from further inspection.
    public var flowsReleased: Int = 0

    /// Flows **currently** held under a bounded peek window because they
    /// carried no name evidence yet — a gauge, not a total: it goes down again
    /// when a held flow is dropped or released.
    public var flowsHeldForInspection: Int = 0

    /// Flows allowed because the address served a scoped *and* an unscoped
    /// Website. **The number to watch**: this is the evidence-bounded policy's
    /// collateral-damage valve, and a non-zero count during a mandatory
    /// enforcement test is the signal that issue #15's architecture-rejection
    /// case may have fired.
    public var ambiguousFlowsAllowed: Int = 0

    /// Flows allowed because nothing attributed them at all.
    public var unattributedFlowsAllowed: Int = 0

    /// Name-to-address associations recorded.
    public var associationsRecorded: Int = 0

    /// Addresses currently held in the association table. A size, not a list.
    public var associatedAddressCount: Int = 0

    public init() {}
}

extension FilterCounters: CustomStringConvertible {
    public var description: String {
        """
        scopeGeneration=\(scopeGeneration) classified=\(flowsClassified) \
        dropped=\(flowsDropped) released=\(flowsReleased) \
        heldForInspection=\(flowsHeldForInspection) ambiguousAllowed=\(ambiguousFlowsAllowed) \
        unattributedAllowed=\(unattributedFlowsAllowed) \
        associationsRecorded=\(associationsRecorded) \
        associatedAddresses=\(associatedAddressCount)
        """
    }
}
