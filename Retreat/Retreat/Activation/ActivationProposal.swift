import Foundation
import RetreatCore
import RetreatIPC

/// A complete, valid answer to "what, and for how long" — the thing beat 3
/// previews and beat 4 confirms.
///
/// Only three states of the flow's drafts can produce one: a real
/// ``CommitmentSelection`` (so never an empty choice), a real
/// ``CommitmentDuration`` (so never zero and never past 24 hours), and a Scope
/// that actually resolved to at least one Website. Everything downstream takes
/// an `ActivationProposal`, which is how the flow makes those three rules
/// structural rather than a checklist someone can forget to run.
///
/// The Scope here is resolved at the moment the proposal is built, and it is
/// the very snapshot the daemon will enforce (ADR 0005) — the preview is not a
/// separate estimate of what would happen.
struct ActivationProposal: Hashable, Sendable {
    let selection: CommitmentSelection
    let duration: CommitmentDuration

    /// The collection exactly as the user saw it when the proposal was built.
    /// It travels to the daemon so the daemon can resolve the Scope itself,
    /// without ever reading the app's store.
    let collectionSnapshot: [Website]

    /// The concrete Scope, resolved now.
    let scope: Scope

    /// Returns `nil` when the selection resolves to no Websites at all: a
    /// Commitment over nothing would claim protection it does not provide, so
    /// there is no proposal to preview or confirm.
    init?(
        selection: CommitmentSelection,
        duration: CommitmentDuration,
        collectionSnapshot: [Website]
    ) {
        let scope = Scope.resolving(selection, from: collectionSnapshot)
        guard !scope.domains.isEmpty else { return nil }
        self.selection = selection
        self.duration = duration
        self.collectionSnapshot = collectionSnapshot
        self.scope = scope
    }

    /// The Scope in a stable order for display.
    var orderedDomains: [Domain] {
        scope.domains.sorted { $0.name < $1.name }
    }

    var websiteCount: Int { scope.domains.count }

    /// A projection, not a promise: powered-off time does not consume the
    /// duration, so this can move later (ADR 0015).
    func projectedEndTime(asOf now: Date) -> ProjectedEndTime {
        ProjectedEndTime(projectingFrom: now, remainingDuration: duration.seconds)
    }

    var request: ActivationRequest {
        ActivationRequest(
            selection: selection,
            collectionSnapshot: collectionSnapshot,
            duration: duration
        )
    }
}
