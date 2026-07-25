import Foundation
import RetreatCore
import Testing

@testable import Retreat

/// Beat 1 of the activation flow (ui-spec §8, ADR 0003): the user picks Groups
/// or the explicit **All Websites** choice, and an empty choice can never be
/// carried forward as if it meant everything.
@MainActor
struct ActivationSelectionDraftTests {
    private let social = Group.ID()
    private let news = Group.ID()

    private var websites: [Website] {
        [
            Website(domain: Domain("reddit.com")!, groups: [social]),
            Website(domain: Domain("instagram.com")!, groups: [social]),
            Website(domain: Domain("theverge.com")!, groups: [news]),
            Website(domain: Domain("youtube.com")!, groups: [social, news]),
            Website(domain: Domain("twitter.com")!, groups: []),
        ]
    }

    @Test func afreshDraftCarriesNoSelectionAtAll() {
        let draft = ActivationSelectionDraft()

        #expect(draft.selection == nil)
        #expect(draft.resolvedWebsiteCount(in: websites) == 0)
    }

    @Test func allWebsitesIsAPositiveChoiceThatIncludesUngroupedWebsites() {
        var draft = ActivationSelectionDraft()
        draft.chooseAllWebsites()

        #expect(draft.selection == .allWebsites)
        #expect(draft.resolvedWebsiteCount(in: websites) == 5)
    }

    @Test func chosenGroupsUnionTheirWebsites() {
        var draft = ActivationSelectionDraft()
        draft.toggleGroup(social)
        draft.toggleGroup(news)

        #expect(draft.selection == .groups(NonEmptySet([social, news])!))
        // reddit, instagram, theverge, youtube — twitter is ungrouped.
        #expect(draft.resolvedWebsiteCount(in: websites) == 4)
    }

    @Test func aWebsiteInTwoChosenGroupsIsCountedOnce() {
        var draft = ActivationSelectionDraft()
        draft.toggleGroup(social)

        #expect(draft.resolvedWebsiteCount(in: websites) == 3)
    }

    @Test func choosingAGroupClearsTheAllWebsitesChoice() {
        var draft = ActivationSelectionDraft()
        draft.chooseAllWebsites()
        draft.toggleGroup(social)

        #expect(draft.choosesAllWebsites == false)
        #expect(draft.selection == .groups(NonEmptySet(social)))
    }

    @Test func choosingAllWebsitesClearsTheChosenGroups() {
        var draft = ActivationSelectionDraft()
        draft.toggleGroup(social)
        draft.chooseAllWebsites()

        #expect(draft.chosenGroups.isEmpty)
        #expect(draft.selection == .allWebsites)
    }

    /// Unpicking the last Group returns to "nothing chosen" — never to a
    /// silent "everything" (ADR 0003).
    @Test func unpickingTheLastGroupLeavesNoSelectionRatherThanEverything() {
        var draft = ActivationSelectionDraft()
        draft.toggleGroup(social)
        draft.toggleGroup(social)

        #expect(draft.selection == nil)
        #expect(draft.resolvedWebsiteCount(in: websites) == 0)
    }

    /// A Group with no Websites in it resolves to nothing, so the flow has
    /// something to refuse on rather than activating an empty Scope.
    @Test func anEmptyGroupResolvesToNoWebsites() {
        var draft = ActivationSelectionDraft()
        draft.toggleGroup(Group.ID())

        #expect(draft.selection != nil)
        #expect(draft.resolvedWebsiteCount(in: websites) == 0)
    }
}
