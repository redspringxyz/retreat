import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The two-screen flow as a state machine (ux-overhaul wireframes,
/// ADR 0004/0005/0014).
///
/// The acceptance criterion these tests exist for: it must be impossible to
/// begin with an empty selection, a duration past 24 hours, or a readiness
/// result that did not pass or is no longer current.
@MainActor
struct ActivationFlowModelTests {
    // MARK: - Fixtures

    private let social = Group.ID()
    private let hollow = Group.ID()

    private var groups: [Group] {
        [Group(id: social, name: "Social"), Group(id: hollow, name: "Reading")]
    }

    private var websites: [Website] {
        [
            Website(domain: Domain("instagram.com")!, groups: [social]),
            Website(domain: Domain("reddit.com")!, groups: [social]),
            Website(domain: Domain("twitter.com")!, groups: []),
        ]
    }

    /// A settable clock, so staleness is a fact a test can state rather than
    /// something it has to wait for.
    ///
    /// `nonisolated` is stated rather than inherited: the model reads it through
    /// a `@Sendable` clock closure, and the target's default isolation must not
    /// decide whether that compiles.
    private nonisolated final class Clock: @unchecked Sendable {
        var now = Date(timeIntervalSinceReferenceDate: 800_000_000)
    }

    private func makeModel(
        readiness: EnforcementReadiness = .ready,
        authority: StubCommitmentAuthorityClient? = nil,
        clock: Clock = Clock(),
        onFinish: @escaping (ActivationFlowModel.Outcome) -> Void = { _ in }
    ) -> ActivationFlowModel {
        ActivationFlowModel(
            websites: websites,
            groups: groups,
            authority: authority ?? StubCommitmentAuthorityClient(),
            readinessChecker: StubEnforcementReadinessChecker(readiness: readiness),
            now: { clock.now },
            onFinish: onFinish
        )
    }

    /// Walks the flow to the review screen with a valid choice.
    private func advancedToReview(_ model: ActivationFlowModel) async {
        model.selectionDraft.chooseAllWebsites()
        await model.continueToReview()
    }

    // MARK: - Screen 1 · Choose

    /// The flow opens with All Websites already chosen — the common case needs
    /// no clicks, and the radio states the choice it is making. Still a stated
    /// choice, never empty-meaning-everything (ADR 0003): the draft continues
    /// to refuse an empty pick, which the next test keeps pinned.
    @Test func theFlowOpensOnChooseWithAllWebsitesChosen() {
        let model = makeModel()

        #expect(model.step == .choose)
        #expect(model.selectionDraft.choosesAllWebsites)
        #expect(model.canReview)
    }

    /// Unpicked back down to nothing, the flow will not advance — the prefill
    /// did not turn empty into everything.
    @Test func chooseWillNotAdvanceWithoutAChoice() async {
        let model = makeModel()
        model.selectionDraft.toggleGroup(hollow)
        model.selectionDraft.toggleGroup(hollow)

        #expect(model.canReview == false)
        await model.continueToReview()

        #expect(model.step == .choose)
    }

    @Test func choosingAllWebsitesWithTheDefaultDurationUnblocksReview() async {
        let model = makeModel()

        model.selectionDraft.chooseAllWebsites()

        #expect(model.canReview)
        #expect(model.resolvedWebsiteCount == 3)

        await model.continueToReview()
        #expect(model.step == .review)
    }

    /// A Group with no Websites is a real choice that resolves to nothing.
    /// It cannot advance — the wireframes dim empty groups rather than
    /// letting the flow walk into an empty Scope.
    @Test func aChoiceThatResolvesToNoWebsitesCannotAdvance() async {
        let model = makeModel()

        model.selectionDraft.toggleGroup(hollow)

        #expect(model.canReview == false)
        await model.continueToReview()
        #expect(model.step == .choose)
    }

    @Test func aDurationPastTwentyFourHoursCannotAdvance() async {
        let model = makeModel()
        model.selectionDraft.chooseAllWebsites()

        model.duration = DurationChoice(mode: .custom, customText: "24:01")

        #expect(model.canReview == false)
        await model.continueToReview()
        #expect(model.step == .choose)
        #expect(model.proposal == nil)
    }

    @Test func aZeroDurationCannotAdvance() async {
        let model = makeModel()
        model.selectionDraft.chooseAllWebsites()

        model.duration = DurationChoice(mode: .custom, customText: "0:00")

        #expect(model.canReview == false)
        await model.continueToReview()
        #expect(model.step == .choose)
    }

    @Test func goingBackKeepsWhatTheUserAlreadyChose() async {
        let model = makeModel()
        model.selectionDraft.chooseAllWebsites()
        model.duration = DurationChoice(mode: .preset(.fourHours))
        await model.continueToReview()

        model.goBack()
        #expect(model.step == .choose)
        #expect(model.duration.isChosen(.fourHours))
        #expect(model.selectionDraft.selection == .allWebsites)
    }

    /// The footer's live consequence tracks the choice.
    @Test func theChooseFooterStatesTheConsequenceLive() {
        let model = makeModel()
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        let formatter = ProjectedEndTimeFormatter(calendar: calendar)

        // The prefilled All Websites choice states its consequence from the
        // first frame…
        let opening = model.chooseSummary(formatter: formatter)
        #expect(opening?.hasPrefix("3 websites · ends around ") == true)

        // …follows the choice as it changes…
        model.selectionDraft.toggleGroup(social)
        let summary = model.chooseSummary(formatter: formatter)
        #expect(summary?.hasPrefix("2 websites · ends around ") == true)

        // …and says nothing when nothing is chosen.
        model.selectionDraft.toggleGroup(social)
        #expect(model.chooseSummary(formatter: formatter) == nil)
    }

    // MARK: - Screen 2 · Review

    @Test func theReviewCarriesTheResolvedScopeAndTheProjectedEndTime() async throws {
        let clock = Clock()
        let model = makeModel(clock: clock)
        model.selectionDraft.toggleGroup(social)
        model.duration = DurationChoice(mode: .preset(.twoHours))
        await model.continueToReview()

        #expect(model.step == .review)
        let proposal = try #require(model.proposal)
        #expect(proposal.orderedDomains.map(\.name) == ["instagram.com", "reddit.com"])
        #expect(
            proposal.projectedEndTime(asOf: clock.now)
                == ProjectedEndTime(date: clock.now.addingTimeInterval(2 * 3600))
        )
    }

    @Test func aReadyCheckLetsTheReviewOfferBeginning() async {
        let model = makeModel(readiness: .ready)
        await advancedToReview(model)

        #expect(model.isCheckingReadiness == false)
        #expect(model.canConfirm)
    }

    // MARK: - Refusal

    /// ADR 0014: a check that does not pass refuses activation. The flow lands
    /// in its refused state instead of a warned-but-proceedable one.
    @Test func aCheckThatDoesNotPassRefusesInsteadOfWarning() async {
        let model = makeModel(readiness: .notReady(.filterNotResponding))
        await advancedToReview(model)

        #expect(model.step == .refused(ActivationRefusal(cause: .filterNotResponding)))
        #expect(model.canConfirm == false)
    }

    @Test func retryRechecksAndReturnsToTheReviewWhenItPasses() async {
        let checker = SwitchableReadinessChecker(readiness: .notReady(.filterNotResponding))
        let model = ActivationFlowModel(
            websites: websites,
            groups: groups,
            authority: StubCommitmentAuthorityClient(),
            readinessChecker: checker,
            now: { Date(timeIntervalSinceReferenceDate: 800_000_000) }
        )
        model.selectionDraft.chooseAllWebsites()
        await model.continueToReview()
        #expect(model.step == .refused(ActivationRefusal(cause: .filterNotResponding)))

        checker.readiness = .ready
        await model.retry()

        #expect(model.step == .review)
        #expect(model.canConfirm)
    }

    @Test func aRefusalStartsNothing() async {
        let authority = StubCommitmentAuthorityClient()
        let model = makeModel(readiness: .notReady(.filterNotResponding), authority: authority)
        await advancedToReview(model)

        await model.beginCommitment()

        #expect(authority.activationRequests.isEmpty)
    }

    /// The refusal keeps the review's facts and offers the way back to the
    /// choice — it is the review screen wearing its refused state, not a
    /// dead end.
    @Test func aRefusalKeepsTheProposalAndTheWayBack() async {
        let model = makeModel(readiness: .notReady(.enforcementUnproven))
        await advancedToReview(model)

        #expect(model.proposal != nil)

        model.goBack()
        #expect(model.step == .choose)
    }

    // MARK: - Begin

    /// A check Retreat established a while ago is a memory, not evidence.
    /// The review stops permitting activation until it is re-established.
    @Test func aStaleCheckWithdrawsConfirmation() async {
        let clock = Clock()
        let model = makeModel(readiness: .ready, clock: clock)
        await advancedToReview(model)
        #expect(model.canConfirm)

        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)

        #expect(model.canConfirm == false)
    }

    @Test func aStaleCheckAlsoRefusesTheActivationItself() async {
        let clock = Clock()
        let authority = StubCommitmentAuthorityClient()
        let model = makeModel(readiness: .ready, authority: authority, clock: clock)
        await advancedToReview(model)
        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)

        await model.beginCommitment()

        #expect(authority.activationRequests.isEmpty)
    }

    /// A press that lands on a gate that has closed must not look like nothing
    /// happened: it re-establishes readiness, which either re-arms the control
    /// or refuses honestly.
    @Test func aPressOnAStaleCheckReEstablishesItRatherThanDoingNothing() async {
        let checker = SwitchableReadinessChecker(readiness: .ready)
        let clock = Clock()
        let authority = StubCommitmentAuthorityClient()
        let model = ActivationFlowModel(
            websites: websites,
            groups: groups,
            authority: authority,
            readinessChecker: checker,
            now: { clock.now }
        )
        model.selectionDraft.chooseAllWebsites()
        await model.continueToReview()

        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)
        checker.readiness = .notReady(.filterNotResponding)
        await model.beginCommitment()

        #expect(authority.activationRequests.isEmpty)
        #expect(model.step == .refused(ActivationRefusal(cause: .filterNotResponding)))
    }

    // MARK: - What the review says about readiness

    /// The readiness line is never blank. A result that aged out says so
    /// rather than leaving a dead forward action unexplained.
    @Test func readinessIsAlwaysDescribedAsCheckingReadyOrExpired() async {
        let clock = Clock()
        let model = makeModel(readiness: .ready, clock: clock)

        #expect(model.readinessSummary == .expired)

        await advancedToReview(model)
        #expect(model.readinessSummary == .ready)

        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)
        #expect(model.readinessSummary == .expired)
    }

    /// Every projection in the flow is taken from the flow's own clock, so the
    /// review and the request describe one instant.
    @Test func theReviewSummaryIsProjectedFromTheFlowsClock() async throws {
        let clock = Clock()
        let model = makeModel(clock: clock)
        model.selectionDraft.chooseAllWebsites()
        model.duration = DurationChoice(mode: .preset(.twoHours))
        await model.continueToReview()

        #expect(model.projectedFrom == clock.now)
        let endTime = try #require(model.projectedEndTime())
        #expect(endTime == ProjectedEndTime(date: clock.now.addingTimeInterval(2 * 3600)))

        let summary = try #require(model.summary(formatter: ProjectedEndTimeFormatter()))
        #expect(summary.headline == "Block 3 websites for 2 hours.")
        #expect(summary.consequence.hasPrefix("Ends around "))
    }

    @Test func beginningTheCommitmentSendsTheChoiceAndSnapshotToTheAuthority() async throws {
        let authority = StubCommitmentAuthorityClient()
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        model.selectionDraft.toggleGroup(social)
        model.duration = DurationChoice(mode: .preset(.oneHour))
        await model.continueToReview()

        await model.beginCommitment()

        let request = try #require(authority.activationRequests.first)
        #expect(request.selection == .groups(NonEmptySet(social)))
        #expect(request.duration == CommitmentDuration.hours(1))
        #expect(request.collectionSnapshot == websites)

        guard case .activated(let status) = try #require(outcome) else {
            Issue.record("expected the flow to hand off an activated status")
            return
        }
        #expect(status.isActive)
    }

    /// Story 30: a second Commitment is never created — the flow hands the
    /// caller straight into strengthening the running one.
    @Test func anAlreadyActiveCommitmentRoutesToStrengthening() async throws {
        let active = ActiveCommitmentStatus(
            activatedAt: .now,
            scopeGeneration: 1,
            scope: [Domain("reddit.com")!],
            remainingDuration: 3600,
            projectedEndTime: ProjectedEndTime(date: .now.addingTimeInterval(3600)),
            latestPermittedEndTime: .now.addingTimeInterval(24 * 3600),
            health: .healthy
        )
        let authority = StubCommitmentAuthorityClient(
            activationFailure: .commitmentAlreadyActive(active: active)
        )
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        await advancedToReview(model)

        await model.beginCommitment()

        guard case .alreadyActive(let reported) = try #require(outcome) else {
            Issue.record("expected the flow to route into strengthening")
            return
        }
        #expect(reported == active)
    }

    @Test func aLostReplyLeavesTheOutcomeUnknown() async {
        let authority = StubCommitmentAuthorityClient(
            activationFailure: .daemonUnavailable(detail: "not installed")
        )
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        await advancedToReview(model)

        await model.beginCommitment()

        #expect(model.step == .refused(ActivationRefusal(cause: .activationUnconfirmed)))
        #expect(outcome == nil)
        authority.publish(SampleCollection.activeStatus())
        await model.retry()
        #expect(authority.activationRequests.count == 1)
        guard case .activated(let status) = outcome else {
            Issue.record("Retry should discover the active Commitment")
            return
        }
        #expect(status.isActive)
    }

    @Test func untestedIdleWaitsForReviewAndCannotActivateAcrossAPathChange() async {
        let untested = DaemonStatus(
            observedAt: .now, commitment: .idle,
            readiness: EnforcementReadinessReport(filterConfigurationIsEnabled: true),
            compatibility: DaemonCompatibility()
        )
        let authority = StubCommitmentAuthorityClient(currentStatus: untested)
        authority.validationSequence = [.passed, .failed(.networkUnavailable), .passed]
        let model = ActivationFlowModel(
            websites: websites, groups: groups, authority: authority,
            readinessChecker: DaemonEnforcementReadinessChecker(authority: authority),
            currentStatus: { authority.currentStatus }
        )
        #expect(model.canReview)
        #expect(!model.canConfirm)
        #expect(authority.validationRequests == 0)

        await model.continueToReview()
        #expect(authority.validationRequests == 1)
        #expect(model.canConfirm)

        authority.publish(untested)
        #expect(!model.canConfirm)
        await model.beginCommitment()
        #expect(authority.validationRequests == 2)
        #expect(!model.canConfirm)
        #expect(authority.activationRequests.isEmpty)

        await model.retry()
        #expect(authority.validationRequests == 3)
        #expect(model.canConfirm)
        #expect(authority.activationRequests.isEmpty)
    }

    @Test func liveRevocationWithdrawsConfirmationWithoutDiscardingSelection() async {
        let authority = StubCommitmentAuthorityClient(currentStatus: DaemonStatus(
            observedAt: .now, commitment: .idle, readiness: SampleCollection.validatedReadiness(),
            compatibility: DaemonCompatibility()
        ))
        let model = ActivationFlowModel(
            websites: websites, groups: groups, authority: authority,
            readinessChecker: StubEnforcementReadinessChecker(readiness: .ready),
            currentStatus: { authority.currentStatus }
        )
        await advancedToReview(model)
        #expect(model.canConfirm)
        authority.publish(DaemonStatus(observedAt: .now, commitment: .idle))
        #expect(!model.canConfirm)
        await model.beginCommitment()
        #expect(authority.activationRequests.isEmpty)
        #expect(model.selectionDraft.choosesAllWebsites)
    }

    @Test func cancellingFinishesWithoutStartingAnything() async {
        let authority = StubCommitmentAuthorityClient()
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        await advancedToReview(model)

        model.cancel()

        #expect(outcome == .cancelled)
        #expect(authority.activationRequests.isEmpty)
    }
}

/// A readiness checker whose answer a test can change between calls, for the
/// refuse-then-retry path.
private final class SwitchableReadinessChecker: EnforcementReadinessChecking, @unchecked Sendable {
    var readiness: EnforcementReadiness

    init(readiness: EnforcementReadiness) {
        self.readiness = readiness
    }

    func checkReadiness() async -> EnforcementReadiness { readiness }
}
