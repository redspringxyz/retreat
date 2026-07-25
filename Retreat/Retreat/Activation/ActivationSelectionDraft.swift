import Foundation
import RetreatCore

/// What beat 1 of the activation flow is holding while the user decides
/// (ui-spec §8, ADR 0003).
///
/// The draft can be *empty* — the user has to start somewhere — but an empty
/// draft has no ``selection``, and ``CommitmentSelection`` is the only thing the
/// rest of the flow accepts. That is the structural half of "an empty selection
/// is not renderable as a proceedable state": All Websites is a positive choice
/// the user makes, never the implicit meaning of picking nothing.
struct ActivationSelectionDraft: Hashable, Sendable {
    /// True only when the user explicitly chose All Websites.
    private(set) var choosesAllWebsites = false

    /// The Groups the user picked. Union semantics: a Website is included when
    /// it belongs to any of them.
    private(set) var chosenGroups: Set<Group.ID> = []

    /// The choice as the domain model expresses it, or `nil` while nothing is
    /// chosen. `nil` is the flow's gate on beat 1.
    var selection: CommitmentSelection? {
        if choosesAllWebsites { return .allWebsites }
        guard let chosen = NonEmptySet(chosenGroups) else { return nil }
        return .groups(chosen)
    }

    /// All Websites and Groups are alternatives, not layers: choosing one
    /// clears the other, so the screen never shows two competing answers.
    mutating func chooseAllWebsites() {
        choosesAllWebsites = true
        chosenGroups = []
    }

    mutating func toggleGroup(_ id: Group.ID) {
        choosesAllWebsites = false
        if chosenGroups.contains(id) {
            chosenGroups.remove(id)
        } else {
            chosenGroups.insert(id)
        }
    }

    func isChosen(_ id: Group.ID) -> Bool {
        chosenGroups.contains(id)
    }

    /// The live count beat 1 shows: how many Websites the current choice
    /// resolves to right now. Zero while nothing is chosen, and zero for a
    /// Group that happens to hold no Websites.
    func resolvedWebsiteCount(in websites: some Sequence<Website>) -> Int {
        selection?.resolvedDomains(from: websites).count ?? 0
    }
}
