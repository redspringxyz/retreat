import Foundation
import RetreatCore

/// The words of the Remove Website confirmation, in its two variants
/// (ADR 0005, story 17).
///
/// The load-bearing variant is the second one: while a Commitment is running,
/// removing a Website edits the collection for *future* Commitments and leaves
/// the domain blocked until the End Time. Saying otherwise would create a false
/// expectation, which is the one thing this dialog exists to prevent.
struct WebsiteDeletionCopy: Hashable, Sendable {
    let domain: Domain

    /// The projected End Time, already formatted (e.g. `"~4:30 PM"`), when the
    /// domain is covered by an active Scope. `nil` in Idle.
    let activeScopeEndTime: String?

    var isInActiveScope: Bool { activeScopeEndTime != nil }

    var title: String {
        isInActiveScope
            ? "Remove \(domain.name) from your collection?"
            : "Remove \(domain.name)?"
    }

    var body: String {
        isInActiveScope
            ? "It’s part of your current Commitment’s Scope."
            : "It’ll be taken out of your collection and any Groups it belongs to. "
                + "You can add it back any time."
    }

    /// The amber caveat, present only in the active-Scope variant. Markdown.
    var warning: String? {
        guard let endTime = activeScopeEndTime else { return nil }
        return "**It stays blocked until the End Time (\(endTime)).** Removing it edits your "
            + "collection for future Commitments — it does not change the one running now."
    }

    var confirmButtonTitle: String {
        isInActiveScope ? "Remove from collection" : "Remove Website"
    }
}
