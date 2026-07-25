import Foundation
import RetreatCore

/// What a proposed strengthening would actually do to the active Scope,
/// resolved **now**.
///
/// This is the value the Add Groups dialog shows before anything is confirmed:
/// the concrete Websites the chosen Groups resolve to, split into the ones that
/// would join the Scope and the ones already in it (ui-spec §9, story 37). The
/// split matters because a Group is a label over one collection — most of what
/// it reaches may already be blocked, and a dialog that only said "add 6
/// Websites" would be overstating what is about to change.
///
/// Resolution happens here rather than in the daemon's reply so the user reads
/// the same list the request carries. The daemon resolves again from the
/// snapshot it is sent, so the two agree by construction (ADR 0005).
struct ScopeAdditionPreview: Hashable, Sendable {
    /// Websites the strengthening would add. Sorted for display.
    let newToScope: [Domain]

    /// Websites the choice reaches that the Scope already covers. Sorted.
    let alreadyInScope: [Domain]

    /// Nothing would change, so there is nothing to confirm. The dialog says so
    /// instead of minting a Scope generation identical to the current one
    /// (mirrors ``RetreatCore/ScopeStrengtheningError/noAdditionalDomains``).
    var addsNothing: Bool { newToScope.isEmpty }

    var resolvedCount: Int { newToScope.count + alreadyInScope.count }

    /// Splits `resolved` against the Scope that is running.
    ///
    /// Coverage is hierarchical: a Scope holding `reddit.com` already covers
    /// `old.reddit.com`, so offering the subdomain as an addition would be
    /// offering a change that makes no difference.
    init(resolved: Set<Domain>, against scope: Scope) {
        var new: [Domain] = []
        var existing: [Domain] = []
        for domain in resolved.sorted(by: { $0.name < $1.name }) {
            if scope.covers(domain) {
                existing.append(domain)
            } else {
                new.append(domain)
            }
        }
        newToScope = new
        alreadyInScope = existing
    }

    /// Resolves a selection against a collection snapshot taken at this moment
    /// (story 37), then splits it.
    init(
        selection: CommitmentSelection,
        collectionSnapshot: some Sequence<Website>,
        against scope: Scope
    ) {
        self.init(
            resolved: selection.resolvedDomains(from: collectionSnapshot),
            against: scope
        )
    }
}
