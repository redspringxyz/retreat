import Foundation
import RetreatCore
import Testing

@testable import RetreatStorage

/// ADR 0003: deleting a Group normally removes only that classification. The
/// confirmation offers an unchecked, opt-in choice to also delete Websites
/// that belong exclusively to the deleted Group; Websites shared with another
/// Group always survive (stories 14–16).
@MainActor
struct GroupDeletionTests {
    let directory: StoreDirectory
    let store: CollectionStore
    let social: Group
    let news: Group

    /// Social holds reddit.com (shared with News) and youtube.com (exclusive).
    /// wikipedia.org is in no Group at all.
    init() throws {
        directory = try StoreDirectory()
        store = CollectionStore(directory: directory.url)
        social = store.createGroup(named: "Social")
        news = store.createGroup(named: "News")
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))
        store.addWebsite(domain: domain("wikipedia.org"))
        try store.setGroups([social.id, news.id], forWebsite: domain("reddit.com"))
        try store.setGroups([social.id], forWebsite: domain("youtube.com"))
    }

    @Test func deletionImpactSeparatesExclusiveFromSharedWebsites() throws {
        let impact = try store.deletionImpact(ofGroup: social.id)

        #expect(impact.exclusiveWebsites.map(\.domain.name) == ["youtube.com"])
        #expect(impact.exclusiveWebsiteCount == 1)
        #expect(impact.sharedWebsites.map(\.domain.name) == ["reddit.com"])
        #expect(impact.sharedWebsiteCount == 1)
    }

    @Test func deletingAGroupRemovesOnlyTheClassificationByDefault() throws {
        let result = try store.deleteGroup(social.id)

        #expect(result.deletedWebsites.isEmpty)
        #expect(result.keptWebsites.map(\.domain.name) == ["reddit.com", "youtube.com"])
        // Reported as they are now: the deleted Group is gone from membership.
        #expect(result.keptWebsites.map(\.groups) == [[news.id], []])

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.groups.map(\.name) == ["News"])
        #expect(reopened.websites.map(\.domain.name) == [
            "reddit.com", "wikipedia.org", "youtube.com",
        ])
        #expect(reopened.website(for: domain("reddit.com"))?.groups == [news.id])
        #expect(reopened.website(for: domain("youtube.com"))?.groups == [])
    }

    @Test func optingInDeletesExclusiveWebsitesAndSharedOnesSurvive() throws {
        let result = try store.deleteGroup(social.id, alsoDeletingExclusiveWebsites: true)

        #expect(result.deletedWebsites.map(\.domain.name) == ["youtube.com"])
        #expect(result.keptWebsites.map(\.domain.name) == ["reddit.com"])

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.websites.map(\.domain.name) == ["reddit.com", "wikipedia.org"])
        #expect(reopened.website(for: domain("reddit.com"))?.groups == [news.id])
    }

    @Test func deletingAGroupNeverTouchesWebsitesOutsideIt() throws {
        try store.deleteGroup(social.id, alsoDeletingExclusiveWebsites: true)

        #expect(store.website(for: domain("wikipedia.org"))?.groups == [])
        #expect(store.websites(inGroup: news.id).map(\.domain.name) == ["reddit.com"])
    }

    @Test func deletingAnUnknownGroupIsRejected() throws {
        let strangerID = Group.ID()

        #expect(throws: CollectionMutationError.unknownGroup(strangerID)) {
            try store.deleteGroup(strangerID)
        }
    }

    /// ADR 0005 / story 18: a Scope resolved before the edit is untouched by
    /// it. The store holds no Commitment state, so there is nothing for a
    /// collection edit to reach.
    @Test func collectionEditsCannotAlterAnAlreadyResolvedScope() throws {
        let scope = Scope.resolving(.groups(NonEmptySet(social.id)), from: store.websites)

        try store.deleteGroup(social.id, alsoDeletingExclusiveWebsites: true)
        store.deleteWebsite(domain("reddit.com"))

        #expect(scope.domains == [domain("reddit.com"), domain("youtube.com")])
        #expect(scope.covers(domain("www.youtube.com")))
    }
}
