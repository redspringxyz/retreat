import Foundation
import RetreatCore
import RetreatStorage
import Testing

@testable import Retreat

/// The collection window's decisions: what the list shows, how a Website gets
/// added, how Group membership is edited, and which confirmation appears.
@MainActor
struct CollectionViewModelTests {
    private func domain(_ name: String) -> Domain { Domain(name)! }

    private func makeViewModel(
        status: EnforcementStatus = .idle,
        store: CollectionStore? = nil
    ) -> CollectionViewModel {
        CollectionViewModel(
            store: store ?? SampleCollection.emptyStore(),
            enforcement: StubEnforcementStatusSource(status: status)
        )
    }

    // MARK: - Sidebar & list

    @Test func allWebsitesIsTheStartingChoiceAndIncludesUngroupedWebsites() {
        let viewModel = makeViewModel(store: SampleCollection.populatedStore())

        #expect(viewModel.sidebarSelection == .allWebsites)
        #expect(viewModel.selectedSidebarTitle == "All Websites")
        #expect(viewModel.visibleWebsites.count == 8)
        #expect(viewModel.visibleWebsites.contains { $0.domain == domain("twitter.com") })
    }

    @Test func choosingAGroupNarrowsTheListToItsMembers() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let social = try #require(store.groups.first { $0.name == "Social" })

        viewModel.sidebarSelection = .group(social.id)

        #expect(viewModel.selectedSidebarTitle == "Social")
        #expect(
            viewModel.visibleWebsites.map(\.domain.name).sorted()
                == ["instagram.com", "reddit.com", "youtube.com"]
        )
    }

    @Test func theFilterNarrowsWhateverIsShowing() {
        let viewModel = makeViewModel(store: SampleCollection.populatedStore())

        viewModel.filterText = "REDDIT"

        #expect(
            viewModel.visibleWebsites.map(\.domain.name) == ["old.reddit.com", "reddit.com"]
        )
    }

    @Test func theFooterTallyIsSingularWhenItShouldBe() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)
        #expect(viewModel.collectionSummary == "0 websites")

        store.addWebsite(domain: domain("reddit.com"))
        #expect(viewModel.collectionSummary == "1 website")
    }

    @Test func groupTokensFollowTheOrderTheUserCreatedGroups() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let youtube = try #require(store.website(for: domain("youtube.com")))

        #expect(viewModel.groupTokens(for: youtube).map(\.name) == ["Social", "Video"])
    }

    // MARK: - Adding a Website

    /// Adding is direct: typing and pressing Return adds it, and the row's
    /// transient note carries what the sheet used to say (ux-overhaul
    /// wireframes; ADR 0002's normalization stays visible through the note).
    @Test func submittingABareDomainAddsItDirectlyWithANote() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "reddit.com"
        viewModel.submitDraftWebsite()

        #expect(store.websites.map(\.domain.name) == ["reddit.com"])
        #expect(viewModel.pendingAddition == nil, "there was no question to ask")
        #expect(viewModel.draftWebsite.isEmpty)
        #expect(viewModel.selectedDomains == [domain("reddit.com")])
        #expect(viewModel.highlightedDomain == domain("reddit.com"))
        #expect(viewModel.freshAdditionNote == "Added · includes all subdomains")
    }

    /// URL cleanup happens silently; the note shows the saved name so the
    /// normalization stays visible without a modal toll booth (ADR 0002).
    @Test func submittingAPastedURLAddsTheRegistrableDomainAndNamesIt() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "https://www.reddit.com/r/all"
        viewModel.submitDraftWebsite()

        #expect(store.websites.map(\.domain.name) == ["reddit.com"])
        #expect(viewModel.freshAdditionNote == "Added as reddit.com · includes all subdomains")
    }

    /// A typed subdomain is the only add that asks — nothing is saved until
    /// the question is answered.
    @Test func aSubdomainStagesTheQuestionWithoutSavingAnything() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()

        #expect(viewModel.pendingAddition?.resolvedDomain == domain("reddit.com"))
        #expect(store.websites.isEmpty, "nothing may be saved before the question is answered")
    }

    @Test func cancellingTheSubdomainQuestionStagesNothing() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()
        viewModel.cancelPendingAddition()

        #expect(store.websites.isEmpty)
        #expect(viewModel.pendingAddition == nil)
    }

    @Test func answeringWithTheWholeSiteSavesTheRegistrableDomain() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()
        viewModel.confirmPendingAddition()

        #expect(store.websites.map(\.domain.name) == ["reddit.com"])
        #expect(viewModel.draftWebsite.isEmpty)
        #expect(viewModel.freshAdditionNote == "Added as reddit.com · includes all subdomains")
    }

    @Test func keepingTheNarrowSubdomainSavesExactlyThat() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()
        viewModel.pendingAddition?.choice = .narrowerSubdomain
        viewModel.confirmPendingAddition()

        #expect(store.websites.map(\.domain.name) == ["old.reddit.com"])
        #expect(viewModel.freshAdditionNote == "Added · includes its own subdomains")
    }

    /// Story 2: a Website is a unique domain, so re-adding one selects and
    /// highlights the row the user already has instead of erroring.
    @Test func reAddingAnExistingWebsiteSelectsTheExistingRow() {
        let store = SampleCollection.emptyStore()
        store.addWebsite(domain: domain("reddit.com"))
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "https://www.reddit.com/"
        viewModel.submitDraftWebsite()

        #expect(viewModel.pendingAddition == nil, "no confirmation is needed to add nothing")
        #expect(viewModel.addWebsiteError == nil)
        #expect(viewModel.freshAdditionNote == "Already in your collection")
        #expect(viewModel.selectedDomains == [domain("reddit.com")])
        #expect(viewModel.highlightedDomain == domain("reddit.com"))
        #expect(store.websites.count == 1)
    }

    /// A subdomain still gets its sheet even when the registrable candidate is
    /// already present — the narrower one may be genuinely new.
    @Test func aSubdomainStillOffersItsChoiceWhenTheParentIsAlreadyPresent() {
        let store = SampleCollection.emptyStore()
        store.addWebsite(domain: domain("reddit.com"))
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()

        let pending = viewModel.pendingAddition
        #expect(pending?.offersSubdomainChoice == true)
        #expect(pending?.resolvedDomainIsAlreadyInCollection == true)
    }

    @Test func revealingARowClearsAFilterThatWouldHideIt() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)
        viewModel.filterText = "youtube"

        viewModel.draftWebsite = "reddit.com"
        viewModel.submitDraftWebsite()

        #expect(viewModel.filterText.isEmpty)
        #expect(viewModel.visibleWebsites.map(\.domain.name) == ["reddit.com"])
    }

    /// Adding into a Group you're viewing adds it to that Group — the row
    /// appears where the user is, rather than bouncing them back to
    /// All Websites on every add (ux-overhaul wireframes).
    @Test func addingIntoAViewedGroupAddsToThatGroup() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let news = try #require(store.groups.first { $0.name == "News" })
        viewModel.sidebarSelection = .group(news.id)

        viewModel.draftWebsite = "bbc.com"
        viewModel.submitDraftWebsite()

        #expect(viewModel.sidebarSelection == .group(news.id))
        #expect(store.website(for: domain("bbc.com"))?.groups.contains(news.id) == true)
        #expect(viewModel.visibleWebsites.contains { $0.domain == domain("bbc.com") })
    }

    @Test func unusableInputExplainsItselfAndStagesNothing() {
        let viewModel = makeViewModel()

        viewModel.draftWebsite = "com"
        viewModel.submitDraftWebsite()

        #expect(viewModel.pendingAddition == nil)
        #expect(viewModel.addWebsiteError?.contains("complete website address") == true)
    }

    @Test func emptyInputDoesNothingAtAll() {
        let viewModel = makeViewModel()

        viewModel.draftWebsite = "   "
        viewModel.submitDraftWebsite()

        #expect(viewModel.pendingAddition == nil)
        #expect(viewModel.addWebsiteError == nil)
    }

    // MARK: - Group membership

    @Test func togglingAGroupAddsThenRemovesTheClassification() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let news = try #require(store.groups.first { $0.name == "News" })
        let reddit = domain("reddit.com")

        viewModel.toggleGroup(news.id, forWebsite: reddit)
        #expect(viewModel.isWebsite(reddit, inGroup: news.id))

        viewModel.toggleGroup(news.id, forWebsite: reddit)
        #expect(!viewModel.isWebsite(reddit, inGroup: news.id))
    }

    /// Unchecking every Group leaves the Website ungrouped — still in
    /// All Websites (ADR 0003, story 13).
    @Test func aWebsiteMayEndUpInNoGroupAndStaysInAllWebsites() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let social = try #require(store.groups.first { $0.name == "Social" })

        viewModel.toggleGroup(social.id, forWebsite: domain("instagram.com"))

        #expect(store.website(for: domain("instagram.com"))?.groups.isEmpty == true)
        #expect(viewModel.visibleWebsites.contains { $0.domain == domain("instagram.com") })
    }

    @Test func draggingRowsOntoASidebarGroupAssignsThem() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let news = try #require(store.groups.first { $0.name == "News" })

        let assigned = viewModel.assignDroppedDomainNames(
            ["reddit.com", "instagram.com"],
            toGroup: news.id
        )

        #expect(assigned)
        #expect(viewModel.isWebsite(domain("reddit.com"), inGroup: news.id))
        #expect(viewModel.isWebsite(domain("instagram.com"), inGroup: news.id))
    }

    @Test func droppingSomethingThatIsNotInTheCollectionChangesNothing() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let news = try #require(store.groups.first { $0.name == "News" })
        let before = store.websites

        #expect(!viewModel.assignDroppedDomainNames(["not-in-here.example"], toGroup: news.id))
        #expect(store.websites == before)
    }

    @Test func creatingAGroupTrimsTheNameAndRefusesAnEmptyOne() {
        let viewModel = makeViewModel()

        #expect(viewModel.createGroup(named: "  Reading  ")?.name == "Reading")
        #expect(viewModel.createGroup(named: "   ") == nil)
        #expect(viewModel.groups.map(\.name) == ["Reading"])
    }

    // MARK: - Deleting a Website

    /// A reversible removal gets no dialog at all — it happens directly, and
    /// ⌘Z brings it back, groups and all (ux-overhaul wireframes, Dialogs).
    @Test func removingAWebsiteInIdleIsDirectAndUndoable() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let groupsBefore = try #require(store.website(for: domain("reddit.com"))).groups
        let undo = UndoManager()
        undo.groupsByEvent = false

        undo.beginUndoGrouping()
        viewModel.requestWebsiteDeletion(domain("reddit.com"), undoManager: undo)
        undo.endUndoGrouping()

        #expect(viewModel.pendingWebsiteDeletion == nil, "no dialog for a reversible removal")
        #expect(store.website(for: domain("reddit.com")) == nil)
        #expect(undo.canUndo)

        undo.undo()

        let restored = try #require(store.website(for: domain("reddit.com")))
        #expect(restored.groups == groupsBefore)

        undo.redo()
        #expect(store.website(for: domain("reddit.com")) == nil)
    }

    /// ADR 0005: the domain stays blocked until the end, and the one removal
    /// that asks is this one.
    @Test func removingAWebsiteInAnActiveScopeAsksAndSaysItStaysBlocked() {
        let store = SampleCollection.populatedStore()
        let commitment = SampleCollection.commitment()
        let viewModel = makeViewModel(status: .active(commitment), store: store)

        viewModel.requestWebsiteDeletion(domain("reddit.com"))

        let copy = viewModel.pendingWebsiteDeletion?.copy
        #expect(copy?.body.contains("stays in your Commitment until around ") == true)
        #expect(store.website(for: domain("reddit.com")) != nil, "nothing removed before confirm")

        viewModel.confirmWebsiteDeletion()

        #expect(store.website(for: domain("reddit.com")) == nil)
        #expect(viewModel.pendingWebsiteDeletion == nil)
    }

    /// Coverage, not membership: a running Commitment holding `reddit.com`
    /// keeps `old.reddit.com` blocked too.
    @Test func aSubdomainCoveredByTheActiveScopeGetsTheSameDialog() {
        let viewModel = makeViewModel(
            status: .active(SampleCollection.commitment()),
            store: SampleCollection.populatedStore()
        )

        viewModel.requestWebsiteDeletion(domain("old.reddit.com"))

        #expect(viewModel.pendingWebsiteDeletion != nil)
    }

    /// A website the running Commitment does not cover is a reversible removal
    /// even while one runs.
    @Test func aWebsiteOutsideTheActiveScopeRemovesDirectly() {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(
            status: .active(SampleCollection.commitment()),
            store: store
        )

        viewModel.requestWebsiteDeletion(domain("twitch.tv"))

        #expect(viewModel.pendingWebsiteDeletion == nil)
        #expect(store.website(for: domain("twitch.tv")) == nil)
    }

    // MARK: - Deleting a Group

    @Test func deletingAGroupKeepsItsWebsitesByDefault() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let social = try #require(store.groups.first { $0.name == "Social" })
        viewModel.sidebarSelection = .group(social.id)

        viewModel.requestGroupDeletion(social.id)
        #expect(viewModel.pendingGroupDeletion?.alsoDeletesExclusiveWebsites == false)

        viewModel.confirmGroupDeletion()

        #expect(store.groups.map(\.name) == ["News", "Video"])
        #expect(store.website(for: domain("reddit.com")) != nil)
        #expect(store.website(for: domain("instagram.com")) != nil)
        #expect(store.website(for: domain("youtube.com"))?.groups.count == 1)
        #expect(viewModel.sidebarSelection == .allWebsites, "the deleted Group cannot stay chosen")
    }

    @Test func theOptInDeletesOnlyTheExclusiveWebsites() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let social = try #require(store.groups.first { $0.name == "Social" })

        viewModel.requestGroupDeletion(social.id)
        viewModel.pendingGroupDeletion?.alsoDeletesExclusiveWebsites = true
        viewModel.confirmGroupDeletion()

        #expect(store.website(for: domain("reddit.com")) == nil)
        #expect(store.website(for: domain("instagram.com")) == nil)
        #expect(store.website(for: domain("youtube.com")) != nil, "shared Websites survive")
    }

    @Test func cancellingAGroupDeletionChangesNothing() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let social = try #require(store.groups.first { $0.name == "Social" })

        viewModel.requestGroupDeletion(social.id)
        viewModel.cancelGroupDeletion()

        #expect(viewModel.pendingGroupDeletion == nil)
        #expect(store.groups.count == 3)
    }

    // MARK: - Status-dependent affordances

    @Test func theStartActionIsUnavailableUntilSetupIsFinished() {
        let viewModel = makeViewModel(
            status: .setupIncomplete,
            store: SampleCollection.populatedStore()
        )

        #expect(viewModel.startCommitmentTitle == "Start Commitment…")
        #expect(
            viewModel.startCommitmentUnavailableReason
                == "Finish setting up Retreat to start a Commitment."
        )
    }

    @Test func theStartActionSaysWhyAnEmptyCollectionCannotStartOne() {
        let viewModel = makeViewModel(store: SampleCollection.emptyStore())

        #expect(
            viewModel.startCommitmentUnavailableReason
                == "Add a website to start a Commitment."
        )
    }

    @Test func theStartActionIsAvailableInIdleWithWebsites() {
        let viewModel = makeViewModel(store: SampleCollection.populatedStore())

        #expect(viewModel.startCommitmentUnavailableReason == nil)
        #expect(viewModel.startCommitmentTitle == "Start Commitment…")
    }

    /// ADR 0006: while a Commitment runs there is never a path that appears to
    /// start a second one.
    @Test func whileActiveTheStartActionBecomesStrengthen() {
        let viewModel = makeViewModel(
            status: .active(SampleCollection.commitment()),
            store: SampleCollection.populatedStore()
        )

        #expect(viewModel.startCommitmentTitle == "Strengthen Commitment…")
        #expect(viewModel.startCommitmentUnavailableReason == nil)
        #expect(viewModel.collectionEditHint != nil)
    }

    @Test func theCollectionStaysEditableWhileACommitmentIsActive() {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(status: .active(SampleCollection.commitment()), store: store)

        viewModel.draftWebsite = "bbc.com"
        viewModel.submitDraftWebsite()

        #expect(store.website(for: domain("bbc.com")) != nil)
    }

    // MARK: - Acting again on a confirmation the model already cleared

    /// Issue #72's teardown window, at the level this target can reach it: a
    /// sheet is still on screen for a moment after the view model clears the
    /// state behind it, so every confirm and cancel has to survive arriving
    /// twice. What no test here can reach is whether SwiftUI re-evaluates that
    /// sheet's body in the window — see `docs/design/ui-spec.md` § 17.
    @Test func confirmingAnAdditionTwiceAddsOneWebsite() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()
        viewModel.confirmPendingAddition()
        #expect(viewModel.pendingAddition == nil)

        viewModel.confirmPendingAddition()

        #expect(store.websites.map(\.domain.name) == ["reddit.com"])
    }

    @Test func cancellingAnAdditionAfterItWasConfirmedStagesNothingNew() {
        let store = SampleCollection.emptyStore()
        let viewModel = makeViewModel(store: store)

        viewModel.draftWebsite = "old.reddit.com"
        viewModel.submitDraftWebsite()
        viewModel.confirmPendingAddition()
        viewModel.cancelPendingAddition()

        #expect(viewModel.pendingAddition == nil)
        #expect(store.websites.count == 1)
    }

    @Test func confirmingAGroupDeletionTwiceDeletesOneGroup() throws {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let social = try #require(store.groups.first { $0.name == "Social" })

        viewModel.requestGroupDeletion(social.id)
        viewModel.confirmGroupDeletion()
        #expect(viewModel.pendingGroupDeletion == nil)

        viewModel.confirmGroupDeletion()

        #expect(store.groups.map(\.name) == ["News", "Video"])
    }

    @Test func confirmingAWebsiteDeletionTwiceRemovesOneWebsite() {
        let store = SampleCollection.populatedStore()
        let viewModel = makeViewModel(store: store)
        let before = store.websites.count

        viewModel.requestWebsiteDeletion(domain("reddit.com"))
        viewModel.confirmWebsiteDeletion()
        #expect(viewModel.pendingWebsiteDeletion == nil)

        viewModel.confirmWebsiteDeletion()

        #expect(store.websites.count == before - 1)
    }
}
