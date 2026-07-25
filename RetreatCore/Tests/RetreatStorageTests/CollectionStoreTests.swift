import Foundation
import RetreatCore
import Testing

@testable import RetreatStorage

@MainActor
struct CollectionStoreTests {
    /// A fresh store directory per test, removed when the test ends.
    let directory: StoreDirectory

    init() throws {
        directory = try StoreDirectory()
    }

    @Test func addedWebsiteSurvivesAFreshStore() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.websites.map(\.domain.name) == ["reddit.com"])
        #expect(reopened.recoverableErrors.isEmpty)
    }

    @Test func reAddingADomainReturnsTheWebsiteAlreadyInTheCollection() throws {
        let store = CollectionStore(directory: directory.url)
        let first = store.addWebsite(domain: domain("reddit.com"))

        let second = store.addWebsite(domain: domain("reddit.com"))

        #expect(first == .added(first.website))
        #expect(first.wasAlreadyInCollection == false)
        #expect(second == .alreadyInCollection(first.website))
        #expect(second.wasAlreadyInCollection)
        #expect(store.websites.count == 1)
    }

    @Test func reAddingADomainReturnsItsGroupMembershipSoTheUICanSelectIt() throws {
        let store = CollectionStore(directory: directory.url)
        let social = store.createGroup(named: "Social")
        store.addWebsite(domain: domain("reddit.com"))
        try store.setGroups([social.id], forWebsite: domain("reddit.com"))

        let outcome = store.addWebsite(domain: domain("reddit.com"))

        #expect(outcome.wasAlreadyInCollection)
        #expect(outcome.website.groups == [social.id])
    }

    @Test func addingUsesTheRegistrableDomainByDefaultAndTheNarrowerOneOnRequest() throws {
        let store = CollectionStore(directory: directory.url)
        let normalizer = DomainNormalizer()
        let pastedURL = try normalizer.normalize("https://www.reddit.com/r/all")
        let subdomain = try normalizer.normalize("old.reddit.com")

        store.addWebsite(pastedURL)
        store.addWebsite(subdomain, choosing: .narrowerSubdomain)
        store.addWebsite(subdomain)

        #expect(store.websites.map(\.domain.name) == ["old.reddit.com", "reddit.com"])
    }

    @Test func renamingAWebsiteKeepsItsGroupMembership() throws {
        let store = CollectionStore(directory: directory.url)
        let social = store.createGroup(named: "Social")
        store.addWebsite(domain: domain("reddit.com"))
        try store.setGroups([social.id], forWebsite: domain("reddit.com"))

        try store.renameWebsite(domain("reddit.com"), to: domain("old.reddit.com"))

        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.websites.map(\.domain.name) == ["old.reddit.com"])
        #expect(reopened.website(for: domain("old.reddit.com"))?.groups == [social.id])
    }

    @Test func renamingOntoADomainAlreadyInTheCollectionIsRejected() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        let existing = store.addWebsite(domain: domain("youtube.com")).website

        #expect(throws: CollectionMutationError.websiteAlreadyExists(existing)) {
            try store.renameWebsite(domain("reddit.com"), to: domain("youtube.com"))
        }
        #expect(store.websites.count == 2)
    }

    @Test func deletedWebsiteStaysDeletedAfterRestart() throws {
        let store = CollectionStore(directory: directory.url)
        store.addWebsite(domain: domain("reddit.com"))
        store.addWebsite(domain: domain("youtube.com"))

        let deleted = store.deleteWebsite(domain("reddit.com"))

        #expect(deleted?.domain == domain("reddit.com"))
        #expect(store.deleteWebsite(domain("reddit.com")) == nil)
        let reopened = CollectionStore(directory: directory.url)
        #expect(reopened.websites.map(\.domain.name) == ["youtube.com"])
    }
}
