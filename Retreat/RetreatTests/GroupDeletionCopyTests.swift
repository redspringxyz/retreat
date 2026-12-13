import RetreatCore
import RetreatStorage
import Testing

@testable import Retreat

/// ADR 0003 and stories 14–16: deleting a group removes a label. The opt-in
/// that also deletes websites is unchecked, and websites shared with another
/// group always survive — shown by the count in the checkbox label, not
/// narrated (ux-overhaul wireframes, Dialogs).
@MainActor
struct GroupDeletionCopyTests {
    private let social = Group(name: "Social")
    private let news = Group(name: "News")
    private let video = Group(name: "Video")

    private func website(_ name: String, _ groups: [Group]) -> Website {
        Website(domain: Domain(name)!, groups: Set(groups.map(\.id)))
    }

    /// The wireframe's example: 6 members, 2 exclusive, 4 shared with News and
    /// Video.
    private func wireframeCopy() -> GroupDeletionCopy {
        let members = [
            website("reddit.com", [social]),
            website("instagram.com", [social]),
            website("youtube.com", [social, video]),
            website("twitter.com", [social, video]),
            website("theverge.com", [social, news]),
            website("bbc.com", [social, news]),
        ]
        return GroupDeletionCopy(
            impact: GroupDeletionImpact(group: social, members: members)
        )
    }

    @Test func titleNamesTheGroup() {
        #expect(wireframeCopy().title == "Delete “Social”?")
    }

    @Test func defaultBodySaysEveryWebsiteStays() {
        #expect(
            wireframeCopy().body(alsoDeletingExclusiveWebsites: false)
                == "You’ll keep 6 websites in your collection."
        )
    }

    /// The opt-in's count is what shows that shared websites survive — the
    /// meta-commentary ("Unchecked by default…") is gone.
    @Test func theOptInNamesTheExclusiveCount() {
        let copy = wireframeCopy()

        #expect(copy.optInLabel == "Also delete the 2 websites found only in this group")
        #expect(copy.confirmButtonTitle == "Delete")
    }

    /// With the opt-in checked the body stays true: it describes the
    /// survivors, and the checkbox already names what goes.
    @Test func checkedBodyDescribesTheSurvivors() {
        #expect(
            wireframeCopy().body(alsoDeletingExclusiveWebsites: true)
                == "The 4 websites shared with other groups stay in your collection."
        )
    }

    @Test func aGroupWithNoWebsitesOffersNoOptIn() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(group: social, members: [])
        )

        #expect(copy.body(alsoDeletingExclusiveWebsites: false) == "This group is empty.")
        #expect(copy.optInLabel == nil)
    }

    @Test func aGroupWhoseWebsitesAreAllSharedOffersNoOptIn() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(
                group: social,
                members: [website("youtube.com", [social, video])]
            )
        )

        #expect(copy.optInLabel == nil)
        #expect(
            copy.body(alsoDeletingExclusiveWebsites: false)
                == "You’ll keep 1 website in your collection."
        )
    }

    @Test func aGroupWhoseWebsitesAreAllExclusiveSaysWhatCheckingItDoes() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(
                group: social,
                members: [website("reddit.com", [social]), website("instagram.com", [social])]
            )
        )

        #expect(
            copy.body(alsoDeletingExclusiveWebsites: true)
                == "This also deletes 2 websites from your collection."
        )
    }

    @Test func singularCopyReadsNaturally() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(
                group: social,
                members: [
                    website("reddit.com", [social]),
                    website("youtube.com", [social, video]),
                ]
            )
        )

        #expect(copy.optInLabel == "Also delete the 1 website found only in this group")
        #expect(
            copy.body(alsoDeletingExclusiveWebsites: true)
                == "The 1 website shared with other groups stays in your collection."
        )
    }
}
