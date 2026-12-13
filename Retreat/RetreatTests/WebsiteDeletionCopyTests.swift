import RetreatCore
import Testing

@testable import Retreat

/// ADR 0005 and story 17: removing a website edits the collection. The one
/// removal that asks is the one the running Commitment covers — the dialog's
/// job is to explain that removal leaves the current Commitment intact.
@MainActor
struct WebsiteDeletionCopyTests {
    private let reddit = Domain("reddit.com")!

    @Test func theDialogNamesTheWebsiteAndProjectedEndOfItsCommitment() {
        let copy = WebsiteDeletionCopy(domain: reddit, activeScopeEndTime: "around 4:30 PM")

        #expect(copy.title == "Remove reddit.com?")
        #expect(
            copy.body
                == "**This website stays in your Commitment until around 4:30 PM.** "
                + "Removing it affects future Commitments only."
        )
        #expect(copy.confirmButtonTitle == "Remove")
    }

    /// The dialog may never suggest the Commitment itself changed.
    @Test func theDialogNeverPromisesTheCommitmentChanges() {
        let body = WebsiteDeletionCopy(domain: reddit, activeScopeEndTime: "around 4:30 PM").body

        #expect(body.contains("future Commitments only"))
        #expect(body.contains("stays in your Commitment"))
    }
}
