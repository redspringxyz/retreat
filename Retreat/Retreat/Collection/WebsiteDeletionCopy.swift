import Foundation
import RetreatCore

/// The words of the remove-while-blocked confirmation (ADR 0005, story 17;
/// ux-overhaul wireframes, Dialogs).
///
/// This dialog exists for exactly one case: the domain is covered by the
/// running Commitment, so removing it edits the collection for *future*
/// Commitments and the domain stays blocked until the end. Saying otherwise
/// would create a false expectation. Removals outside a running Commitment
/// get no dialog at all — they are reversible, and ⌘Z is the safety net.
struct WebsiteDeletionCopy: Hashable, Sendable {
    let domain: Domain

    /// The projected end, already formatted (e.g. `"around 4:30 PM"`).
    let activeScopeEndTime: String

    var title: String { "Remove \(domain.name)?" }

    /// Keep the commitment separate from its current blocking status.
    var body: String {
        "**This website stays in your Commitment until \(activeScopeEndTime).** "
            + "Removing it affects future Commitments only."
    }

    var confirmButtonTitle: String { "Remove" }
}
