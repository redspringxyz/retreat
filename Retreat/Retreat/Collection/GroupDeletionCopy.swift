import Foundation
import RetreatCore
import RetreatStorage

/// The words of the Delete Group confirmation (ADR 0003, stories 14–16).
///
/// The dialog's job is to make one thing legible before anything is destroyed:
/// deleting a Group removes a *classification*. Websites stay unless the user
/// deliberately opts in, and Websites shared with another Group always survive.
struct GroupDeletionCopy: Hashable, Sendable {
    let impact: GroupDeletionImpact

    /// Names of the other Groups the shared Websites belong to, in the order
    /// the user created them.
    let otherGroupNames: [String]

    init(impact: GroupDeletionImpact, otherGroupNames: [String]) {
        self.impact = impact
        self.otherGroupNames = otherGroupNames
    }

    /// Derives the shared Websites' other Group names from the collection's
    /// Group order.
    init(impact: GroupDeletionImpact, allGroups: [Group]) {
        let shared = Set(impact.sharedWebsites.flatMap(\.groups)).subtracting([impact.group.id])
        self.init(
            impact: impact,
            otherGroupNames: allGroups.filter { shared.contains($0.id) }.map(\.name)
        )
    }

    var title: String { "Delete the “\(impact.group.name)” Group?" }

    /// What the deletion will actually do, tracking the opt-in so the sentence
    /// stays true whichever way the checkbox is set.
    func body(alsoDeletingExclusiveWebsites: Bool) -> String {
        let lead = "This removes the Group label."
        guard !impact.members.isEmpty else {
            return "\(lead) No Websites belong to it."
        }
        guard alsoDeletingExclusiveWebsites, impact.exclusiveWebsiteCount > 0 else {
            return "\(lead) \(Self.stayClause(count: impact.members.count, sharedOnly: false))"
        }
        // With the opt-in armed the paragraph must name *both* halves of the
        // split: what is being deleted and what survives (ADR 0003).
        let exclusive = impact.exclusiveWebsiteCount
        let deletes = "It also deletes \(Self.exclusivePhrase(count: exclusive)) "
            + "that \(exclusive == 1 ? "belongs" : "belong") only to it."
        guard impact.sharedWebsiteCount > 0 else {
            return "\(lead) \(deletes)"
        }
        return "\(lead) \(deletes) "
            + Self.stayClause(count: impact.sharedWebsiteCount, sharedOnly: true)
    }

    /// The opt-in checkbox label — `nil` when the Group has no exclusive
    /// Websites, in which case there is nothing to opt into. Markdown.
    var optInLabel: String? {
        guard impact.exclusiveWebsiteCount > 0 else { return nil }
        let count = impact.exclusiveWebsiteCount
        return "Also delete the **\(Self.exclusivePhrase(count: count))** that "
            + "\(count == 1 ? "belongs" : "belong") only to this Group."
    }

    /// The reassurance under the checkbox: which Websites always survive, and
    /// which Groups keep them (story 16). `nil` when none are shared.
    var optInDetail: String? {
        let shared = impact.sharedWebsiteCount
        guard shared > 0 else { return nil }
        let subject = shared == 1 ? "The other Website is" : "The other \(shared) are"
        guard !otherGroupNames.isEmpty else {
            return "\(subject) shared with another Group and will always survive."
        }
        return "\(subject) shared with \(otherGroupNames.joined(separator: "/")) "
            + "and will always survive."
    }

    /// Stated plainly so the default is unmistakable (ADR 0003).
    var optInFootnote: String? {
        impact.exclusiveWebsiteCount > 0 ? "Unchecked by default — you opt in to deletion." : nil
    }

    var confirmButtonTitle: String { "Delete Group" }

    private static func exclusivePhrase(count: Int) -> String {
        counted(count, "Website", "Websites")
    }

    private static func stayClause(count: Int, sharedOnly: Bool) -> String {
        switch (count, sharedOnly) {
        case (1, false):
            return "The Website in it stays in your collection and in All Websites."
        case (1, true):
            return "The Website shared with another Group stays in your collection and in "
                + "All Websites."
        case (_, false):
            return "The \(count) Websites in it stay in your collection and in All Websites."
        case (_, true):
            return "The \(count) Websites shared with other Groups stay in your collection and "
                + "in All Websites."
        }
    }
}
