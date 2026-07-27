import Foundation
import RetreatCore
import RetreatStorage

/// The words of the Delete Group confirmation (ADR 0003, stories 14–16;
/// ux-overhaul wireframes, Dialogs).
///
/// The dialog's job is to make one thing legible before anything is destroyed:
/// deleting a group removes a *label*. Websites stay unless the user
/// deliberately opts in, and websites shared with another group always
/// survive — shown by the count in the checkbox label, not narrated.
struct GroupDeletionCopy: Hashable, Sendable {
    let impact: GroupDeletionImpact

    init(impact: GroupDeletionImpact) {
        self.impact = impact
    }

    /// Kept for call sites that already derive the other groups; the names no
    /// longer appear in the copy — the counts carry the split.
    init(impact: GroupDeletionImpact, allGroups: [Group]) {
        self.init(impact: impact)
    }

    var title: String { "Delete “\(impact.group.name)”?" }

    /// What the deletion will actually do, tracking the opt-in so the sentence
    /// stays true whichever way the checkbox is set.
    func body(alsoDeletingExclusiveWebsites: Bool) -> String {
        let members = impact.members.count
        guard members > 0 else { return "No websites belong to it." }

        if alsoDeletingExclusiveWebsites, impact.exclusiveWebsiteCount > 0 {
            let shared = impact.sharedWebsiteCount
            guard shared > 0 else {
                return "Its \(counted(members, "website", "websites")) will be deleted with it."
            }
            return "The \(counted(shared, "website", "websites")) shared with other groups "
                + "\(shared == 1 ? "stays" : "stay") in your collection."
        }

        return "Its \(counted(members, "website", "websites")) "
            + "\(members == 1 ? "stays" : "stay") in your collection."
    }

    /// The opt-in checkbox label — `nil` when the group has no exclusive
    /// websites, in which case there is nothing to opt into. The count is what
    /// shows that shared websites survive (wireframes).
    var optInLabel: String? {
        let count = impact.exclusiveWebsiteCount
        guard count > 0 else { return nil }
        return "Also delete the \(counted(count, "website", "websites")) "
            + "\(count == 1 ? "that is" : "that are") only in this group"
    }

    var confirmButtonTitle: String { "Delete" }
}
