import RetreatCore
import Testing

@testable import Retreat

/// ADR 0005 and story 17: removing a Website edits the collection. When the
/// domain is in an active Scope, the confirmation must say it stays blocked
/// until the End Time.
@MainActor
struct WebsiteDeletionCopyTests {
    private let reddit = Domain("reddit.com")!

    @Test func idleVariantIsTheSimpleOne() {
        let copy = WebsiteDeletionCopy(domain: reddit, activeScopeEndTime: nil)

        #expect(!copy.isInActiveScope)
        #expect(copy.title == "Remove reddit.com?")
        #expect(
            copy.body
                == "It’ll be taken out of your collection and any Groups it belongs to. You can "
                + "add it back any time."
        )
        #expect(copy.warning == nil)
        #expect(copy.confirmButtonTitle == "Remove Website")
    }

    @Test func activeScopeVariantSaysTheDomainStaysBlockedUntilTheEndTime() {
        let copy = WebsiteDeletionCopy(domain: reddit, activeScopeEndTime: "~4:30 PM")

        #expect(copy.isInActiveScope)
        #expect(copy.title == "Remove reddit.com from your collection?")
        #expect(copy.body == "It’s part of your current Commitment’s Scope.")
        #expect(
            copy.warning
                == "**It stays blocked until the End Time (~4:30 PM).** Removing it edits your "
                + "collection for future Commitments — it does not change the one running now."
        )
        #expect(copy.confirmButtonTitle == "Remove from collection")
    }

    /// The warning may never suggest the Commitment itself changed.
    @Test func activeScopeVariantNeverPromisesTheCommitmentChanges() {
        let warning = WebsiteDeletionCopy(domain: reddit, activeScopeEndTime: "~4:30 PM").warning

        #expect(warning?.contains("does not change the one running now") == true)
    }
}
