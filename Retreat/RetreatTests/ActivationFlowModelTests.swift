import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The four-beat flow as a state machine (ui-spec §8, ADR 0004/0005/0014).
///
/// The acceptance criterion these tests exist for: it must be impossible to
/// reach Confirm with an empty selection, a duration past 24 hours, or a
/// readiness result that did not pass or is no longer current.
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

    /// Walks the flow to the preview beat with a valid choice.
    private func advancedToPreview(_ model: ActivationFlowModel) async {
        model.selectionDraft.chooseAllWebsites()
        model.continueFromWhat()
        await model.continueFromDuration()
    }

    // MARK: - Beat 1

    @Test func theFlowOpensOnBeatOneWithNothingChosen() {
        let model = makeModel()

        #expect(model.step == .chooseWhat)
        #expect(model.canContinueFromWhat == false)
    }

    @Test func beatOneWillNotAdvanceWithoutAChoice() {
        let model = makeModel()

        model.continueFromWhat()

        #expect(model.step == .chooseWhat)
    }

    @Test func choosingAllWebsitesUnblocksBeatOne() {
        let model = makeModel()

        model.selectionDraft.chooseAllWebsites()

        #expect(model.canContinueFromWhat)
        #expect(model.resolvedWebsiteCount == 3)

        model.continueFromWhat()
        #expect(model.step == .chooseDuration)
    }

    /// A Group with no Websites is a real choice that resolves to nothing.
    /// Beat 1 says so rather than letting the flow walk into an empty Scope.
    @Test func aChoiceThatResolvesToNoWebsitesCannotAdvanceAndSaysWhy() {
        let model = makeModel()

        model.selectionDraft.toggleGroup(hollow)

        #expect(model.canContinueFromWhat == false)
        #expect(model.whatBeatProblem == "The Groups you chose don’t contain any Websites yet.")

        model.continueFromWhat()
        #expect(model.step == .chooseWhat)
    }

    // MARK: - Beat 2

    @Test func beatTwoWillNotAdvanceOnADurationPastTwentyFourHours() async {
        let model = makeModel()
        model.selectionDraft.chooseAllWebsites()
        model.continueFromWhat()

        model.duration = DurationChoice(mode: .custom, customHours: 24, customMinutes: 1)

        #expect(model.canContinueFromDuration == false)
        await model.continueFromDuration()
        #expect(model.step == .chooseDuration)
        #expect(model.proposal == nil)
    }

    @Test func beatTwoWillNotAdvanceOnAZeroDuration() async {
        let model = makeModel()
        model.selectionDraft.chooseAllWebsites()
        model.continueFromWhat()

        model.duration = DurationChoice(mode: .custom, customHours: 0, customMinutes: 0)

        #expect(model.canContinueFromDuration == false)
        await model.continueFromDuration()
        #expect(model.step == .chooseDuration)
    }

    @Test func goingBackKeepsWhatTheUserAlreadyChose() async {
        let model = makeModel()
        model.selectionDraft.chooseAllWebsites()
        model.continueFromWhat()
        model.duration = DurationChoice(mode: .preset(.fourHours))
        await model.continueFromDuration()

        model.goBack()
        #expect(model.step == .chooseDuration)
        #expect(model.duration.isChosen(.fourHours))

        model.goBack()
        #expect(model.step == .chooseWhat)
        #expect(model.selectionDraft.selection == .allWebsites)
    }

    // MARK: - Beat 3

    @Test func thePreviewCarriesTheResolvedScopeAndTheProjectedEndTime() async throws {
        let clock = Clock()
        let model = makeModel(clock: clock)
        model.selectionDraft.toggleGroup(social)
        model.continueFromWhat()
        model.duration = DurationChoice(mode: .preset(.twoHours))
        await model.continueFromDuration()

        #expect(model.step == .preview)
        let proposal = try #require(model.proposal)
        #expect(proposal.orderedDomains.map(\.name) == ["instagram.com", "reddit.com"])
        #expect(
            proposal.projectedEndTime(asOf: clock.now)
                == ProjectedEndTime(date: clock.now.addingTimeInterval(2 * 3600))
        )
    }

    @Test func aReadyCheckLetsThePreviewOfferConfirmation() async {
        let model = makeModel(readiness: .ready)
        await advancedToPreview(model)

        #expect(model.isCheckingReadiness == false)
        #expect(model.canConfirm)
    }

    // MARK: - Refusal

    /// ADR 0014: a check that does not pass refuses activation. The flow lands
    /// in its terminal refusal state instead of a warned-but-proceedable one.
    @Test func aCheckThatDoesNotPassRefusesInsteadOfWarning() async {
        let model = makeModel(readiness: .notReady(.filterNotResponding))
        await advancedToPreview(model)

        #expect(model.step == .refused(ActivationRefusal(cause: .filterNotResponding)))
        #expect(model.canConfirm == false)
    }

    @Test func confirmIsUnreachableFromARefusal() async {
        let model = makeModel(readiness: .notReady(.enforcementUnproven))
        await advancedToPreview(model)

        model.continueToConfirm()

        #expect(model.step == .refused(ActivationRefusal(cause: .enforcementUnproven)))
    }

    @Test func retryRechecksAndReturnsToThePreviewWhenItPasses() async {
        let checker = SwitchableReadinessChecker(readiness: .notReady(.filterNotResponding))
        let model = ActivationFlowModel(
            websites: websites,
            groups: groups,
            authority: StubCommitmentAuthorityClient(),
            readinessChecker: checker,
            now: { Date(timeIntervalSinceReferenceDate: 800_000_000) }
        )
        model.selectionDraft.chooseAllWebsites()
        model.continueFromWhat()
        await model.continueFromDuration()
        #expect(model.step == .refused(ActivationRefusal(cause: .filterNotResponding)))

        checker.readiness = .ready
        await model.retry()

        #expect(model.step == .preview)
        #expect(model.canConfirm)
    }

    @Test func aRefusalStartsNothing() async {
        let authority = StubCommitmentAuthorityClient()
        let model = makeModel(readiness: .notReady(.filterNotResponding), authority: authority)
        await advancedToPreview(model)

        await model.beginCommitment()

        #expect(authority.activationRequests.isEmpty)
    }

    // MARK: - Beat 4

    @Test func confirmIsReachableOnlyWithAFreshPassingCheck() async {
        let model = makeModel(readiness: .ready)
        await advancedToPreview(model)

        model.continueToConfirm()

        #expect(model.step == .confirm)
    }

    /// A check Retreat established a while ago is a memory, not evidence.
    /// The confirm beat stops permitting activation until it is re-established.
    @Test func aStaleCheckWithdrawsConfirmation() async {
        let clock = Clock()
        let model = makeModel(readiness: .ready, clock: clock)
        await advancedToPreview(model)
        model.continueToConfirm()
        #expect(model.canConfirm)

        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)

        #expect(model.canConfirm == false)
    }

    @Test func aStaleCheckAlsoRefusesTheActivationItself() async {
        let clock = Clock()
        let authority = StubCommitmentAuthorityClient()
        let model = makeModel(readiness: .ready, authority: authority, clock: clock)
        await advancedToPreview(model)
        model.continueToConfirm()
        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)

        await model.beginCommitment()

        #expect(authority.activationRequests.isEmpty)
    }

    /// A hold that lands on a gate that has closed must not look like nothing
    /// happened: it re-establishes readiness, which either re-arms the control
    /// or refuses honestly.
    @Test func aHoldOnAStaleCheckReEstablishesItRatherThanDoingNothing() async {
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
        model.continueFromWhat()
        await model.continueFromDuration()
        model.continueToConfirm()

        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)
        checker.readiness = .notReady(.filterNotResponding)
        await model.beginCommitment()

        #expect(authority.activationRequests.isEmpty)
        #expect(model.step == .refused(ActivationRefusal(cause: .filterNotResponding)))
    }

    // MARK: - What the beats say about readiness

    /// The readiness line is never blank. A result that aged out says so
    /// rather than leaving a dead forward action unexplained (ui-spec §2).
    @Test func readinessIsAlwaysDescribedAsCheckingReadyOrExpired() async {
        let clock = Clock()
        let model = makeModel(readiness: .ready, clock: clock)

        #expect(model.readinessSummary == .expired)

        await advancedToPreview(model)
        #expect(model.readinessSummary == .ready)

        clock.now = clock.now.addingTimeInterval(ReadinessResult.maximumAge + 1)
        #expect(model.readinessSummary == .expired)
    }

    /// Every projection in the flow is taken from the flow's own clock, so the
    /// preview, the confirm beat and the request all describe one instant.
    @Test func theConfirmSummaryIsProjectedFromTheFlowsClock() async throws {
        let clock = Clock()
        let model = makeModel(clock: clock)
        model.selectionDraft.chooseAllWebsites()
        model.continueFromWhat()
        model.duration = DurationChoice(mode: .preset(.twoHours))
        await model.continueFromDuration()

        #expect(model.projectedFrom == clock.now)
        let endTime = try #require(model.projectedEndTime())
        #expect(endTime == ProjectedEndTime(date: clock.now.addingTimeInterval(2 * 3600)))

        let summary = try #require(model.summary(formatter: ProjectedEndTimeFormatter()))
        #expect(summary.headline == "Block 3 Websites for 2 hours.")
    }

    @Test func beginningTheCommitmentSendsTheChoiceAndSnapshotToTheAuthority() async throws {
        let authority = StubCommitmentAuthorityClient()
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        model.selectionDraft.toggleGroup(social)
        model.continueFromWhat()
        model.duration = DurationChoice(mode: .preset(.oneHour))
        await model.continueFromDuration()
        model.continueToConfirm()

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
    /// caller straight into strengthening the running one (ticket 0010).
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
        await advancedToPreview(model)
        model.continueToConfirm()

        await model.beginCommitment()

        guard case .alreadyActive(let reported) = try #require(outcome) else {
            Issue.record("expected the flow to route into strengthening")
            return
        }
        #expect(reported == active)
    }

    @Test func aDaemonRefusalLandsInTheRefusalStateRatherThanActivating() async {
        let authority = StubCommitmentAuthorityClient(
            activationFailure: .daemonUnavailable(detail: "not installed")
        )
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        await advancedToPreview(model)
        model.continueToConfirm()

        await model.beginCommitment()

        #expect(model.step == .refused(ActivationRefusal(cause: .daemonUnavailable)))
        #expect(outcome == nil)
    }

    // MARK: - The rail

    @Test func everyBeatKnowsItsNumberAndTheRefusalIsNotABeat() {
        #expect(ActivationFlowModel.Step.chooseWhat.beatNumber == 1)
        #expect(ActivationFlowModel.Step.chooseDuration.beatNumber == 2)
        #expect(ActivationFlowModel.Step.preview.beatNumber == 3)
        #expect(ActivationFlowModel.Step.confirm.beatNumber == 4)
        #expect(
            ActivationFlowModel.Step.refused(ActivationRefusal(cause: .unspecified)).beatNumber
                == nil
        )
    }

    @Test func cancellingFinishesWithoutStartingAnything() async {
        let authority = StubCommitmentAuthorityClient()
        var outcome: ActivationFlowModel.Outcome?
        let model = makeModel(authority: authority) { outcome = $0 }
        await advancedToPreview(model)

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
