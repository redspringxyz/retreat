import RetreatCore
import RetreatStorage
import Testing

@testable import Retreat

/// ADR 0003 and stories 14–16: deleting a Group removes a classification. The
/// opt-in that also deletes Websites is unchecked, and Websites shared with
/// another Group always survive — the dialog has to make that legible.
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
            impact: GroupDeletionImpact(group: social, members: members),
            allGroups: [social, news, video]
        )
    }

    @Test func titleNamesTheGroup() {
        #expect(wireframeCopy().title == "Delete the “Social” Group?")
    }

    @Test func defaultBodySaysEveryWebsiteStays() {
        #expect(
            wireframeCopy().body(alsoDeletingExclusiveWebsites: false)
                == "This removes the Group label. The 6 Websites in it stay in your collection "
                + "and in All Websites."
        )
    }

    @Test func optInNamesTheExclusiveCountAndTheSharedSurvivors() {
        let copy = wireframeCopy()

        #expect(
            copy.optInLabel
                == "Also delete the **2 Websites** that belong only to this Group."
        )
        #expect(
            copy.optInDetail
                == "The other 4 are shared with News/Video and will always survive."
        )
        #expect(copy.optInFootnote == "Unchecked by default — you opt in to deletion.")
        #expect(copy.confirmButtonTitle == "Delete Group")
    }

    /// With the opt-in checked the body must name both halves of the split:
    /// what is destroyed and what survives.
    @Test func checkedBodyNamesWhatIsDeletedAndWhatSurvives() {
        #expect(
            wireframeCopy().body(alsoDeletingExclusiveWebsites: true)
                == "This removes the Group label. It also deletes 2 Websites that belong only "
                + "to it. The 4 Websites shared with other Groups stay in your collection and "
                + "in All Websites."
        )
    }

    @Test func aGroupWithNoWebsitesOffersNoOptIn() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(group: social, members: []),
            allGroups: [social]
        )

        #expect(
            copy.body(alsoDeletingExclusiveWebsites: false)
                == "This removes the Group label. No Websites belong to it."
        )
        #expect(copy.optInLabel == nil)
        #expect(copy.optInDetail == nil)
        #expect(copy.optInFootnote == nil)
    }

    @Test func aGroupWhoseWebsitesAreAllSharedOffersNoOptIn() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(
                group: social,
                members: [website("youtube.com", [social, video])]
            ),
            allGroups: [social, news, video]
        )

        #expect(copy.optInLabel == nil)
        #expect(
            copy.body(alsoDeletingExclusiveWebsites: false)
                == "This removes the Group label. The Website in it stays in your collection and "
                + "in All Websites."
        )
    }

    @Test func aGroupWhoseWebsitesAreAllExclusiveSaysWhatCheckingItDoes() {
        let copy = GroupDeletionCopy(
            impact: GroupDeletionImpact(
                group: social,
                members: [website("reddit.com", [social]), website("instagram.com", [social])]
            ),
            allGroups: [social]
        )

        #expect(copy.optInDetail == nil)
        #expect(
            copy.body(alsoDeletingExclusiveWebsites: true)
                == "This removes the Group label. It also deletes 2 Websites that belong only "
                + "to it."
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
            ),
            allGroups: [social, video]
        )

        #expect(
            copy.optInLabel
                == "Also delete the **1 Website** that belongs only to this Group."
        )
        #expect(
            copy.optInDetail
                == "The other Website is shared with Video and will always survive."
        )
        #expect(
            copy.body(alsoDeletingExclusiveWebsites: true)
                == "This removes the Group label. It also deletes 1 Website that belongs only "
                + "to it. The Website shared with another Group stays in your collection and in "
                + "All Websites."
        )
    }
}
