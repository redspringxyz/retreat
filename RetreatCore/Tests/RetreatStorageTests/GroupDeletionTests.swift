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
    /// social: reddit (also news), youtube (exclusive) — plus ungrouped wikipedia.
    private func makeStore(in directory: StoreDirectory) throws -> (
        store: CollectionStore, social: Group, news: Group
    ) {
        let store = CollectionStore(directory: directory.url)
        let social = store.createGroup(named: "Social")
        let news = store.createGroup(named: "News")
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))
        store.addWebsite(domain: domain("wikipedia.org"))
        try store.setGroups([social.id, news.id], forWebsite: domain("reddit.com"))
        try store.setGroups([social.id], forWebsite: domain("youtube.com"))
        return (store, social, news)
    }

    @Test func deletionImpactSeparatesExclusiveFromSharedWebsites() throws {
        let directory = try StoreDirectory()
        let (store, social, _) = try makeStore(in: directory)

        let impact = try store.deletionImpact(ofGroup: social.id)

        #expect(impact.exclusiveWebsites.map(\.domain.name) == ["youtube.com"])
        #expect(impact.sharedWebsites.map(\.domain.name) == ["reddit.com"])
    }

    @Test func deletingAGroupRemovesOnlyTheClassificationByDefault() throws {
        let directory = try StoreDirectory()
        let (store, social, news) = try makeStore(in: directory)

        let result = try store.deleteGroup(social.id)

        #expect(result.deletedWebsites.isEmpty)
        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.groups.map(\.name) == ["News"])
        #expect(reopened.websites.map(\.domain.name) == [
            "reddit.com", "wikipedia.org", "youtube.com",
        ])
        #expect(reopened.website(for: domain("reddit.com"))?.groups == [news.id])
        #expect(reopened.website(for: domain("youtube.com"))?.groups == [])
    }

    @Test func optingInDeletesExclusiveWebsitesAndSharedOnesSurvive() throws {
        let directory = try StoreDirectory()
        let (store, social, news) = try makeStore(in: directory)

        let result = try store.deleteGroup(social.id, alsoDeletingExclusiveWebsites: true)

        #expect(result.deletedWebsites.map(\.domain.name) == ["youtube.com"])
        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.websites.map(\.domain.name) == ["reddit.com", "wikipedia.org"])
        #expect(reopened.website(for: domain("reddit.com"))?.groups == [news.id])
    }

    @Test func deletingAnUnknownGroupIsRejected() throws {
        let store = CollectionStore(directory: try StoreDirectory().url)
        let strangerID = Group.ID()

        #expect(throws: CollectionMutationError.unknownGroup(strangerID)) {
            _ = try store.deleteGroup(strangerID)
        }
    }

    /// ADR 0005 / story 18: a Scope resolved before the edit is untouched by
    /// it. The store holds no Commitment state, so there is nothing for a
    /// collection edit to reach.
    @Test func collectionEditsCannotAlterAnAlreadyResolvedScope() throws {
        let directory = try StoreDirectory()
        let (store, social, _) = try makeStore(in: directory)
        let scope = Scope.resolving(.groups(NonEmptySet(social.id)), from: store.websites)

        _ = try store.deleteGroup(social.id, alsoDeletingExclusiveWebsites: true)
        _ = store.deleteWebsite(domain("reddit.com"))

        #expect(scope.domains == [domain("reddit.com"), domain("youtube.com")])
        #expect(scope.covers(domain("www.youtube.com")))
    }
}
