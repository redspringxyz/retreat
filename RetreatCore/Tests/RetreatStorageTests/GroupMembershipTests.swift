import Foundation
import RetreatCore
import Testing

@testable import RetreatStorage

@MainActor
struct GroupMembershipTests {
    let directory: StoreDirectory

    init() throws {
        directory = try StoreDirectory()
    }

    @Test func websiteBelongsToZeroOneOrSeveralGroupsAcrossRestarts() throws {
        let store = CollectionStore(directory: directory.url)
        let social = store.createGroup(named: "Social")
        let news = store.createGroup(named: "News")
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("news.ycombinator.com"))
        store.addWebsite(domain: domain("youtube.com"))

        try store.setGroups([social.id, news.id], forWebsite: domain("reddit.com"))
        try store.setGroups([news.id], forWebsite: domain("news.ycombinator.com"))

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.groups.map(\.name) == ["Social", "News"])
        #expect(reopened.website(for: domain("reddit.com"))?.groups == [social.id, news.id])
        #expect(reopened.websites(inGroup: news.id).map(\.domain.name) == [
            "news.ycombinator.com", "reddit.com",
        ])
        #expect(reopened.ungroupedWebsites.map(\.domain.name) == ["youtube.com"])
    }

    @Test func websiteCanBeAddedToAndRemovedFromAGroupOneGroupAtATime() throws {
        let store = CollectionStore(directory: directory.url)
        let social = store.createGroup(named: "Social")
        let news = store.createGroup(named: "News")
        store.addWebsite(domain: domain("reddit.com"))

        try store.addWebsite(domain("reddit.com"), toGroup: social.id)
        try store.addWebsite(domain("reddit.com"), toGroup: news.id)
        try store.removeWebsite(domain("reddit.com"), fromGroup: social.id)

        #expect(store.website(for: domain("reddit.com"))?.groups == [news.id])
    }

    @Test func membershipEditsRejectAGroupThatIsNotInTheCollection() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        let strangerID = Group.ID()

        #expect(throws: CollectionMutationError.unknownGroup(strangerID)) {
            try store.setGroups([strangerID], forWebsite: domain("reddit.com"))
        }
        #expect(throws: CollectionMutationError.unknownWebsite(domain("example.com"))) {
            try store.setGroups([], forWebsite: domain("example.com"))
        }
    }

    @Test func groupCanBeRenamedWithoutDisturbingMembership() throws {
        let store = CollectionStore(directory: directory.url)
        let social = store.createGroup(named: "Social")
        store.addWebsite(domain: domain("reddit.com"))
        try store.setGroups([social.id], forWebsite: domain("reddit.com"))

        try store.renameGroup(social.id, to: "Time sinks")

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.groups.map(\.name) == ["Time sinks"])
        #expect(reopened.websites(inGroup: social.id).map(\.domain.name) == ["reddit.com"])
    }

    @Test func renamingAnUnknownGroupIsRejected() throws {
        let store = CollectionStore(directory: directory.url)
        let strangerID = Group.ID()

        #expect(throws: CollectionMutationError.unknownGroup(strangerID)) {
            try store.renameGroup(strangerID, to: "Nowhere")
        }
    }
}
