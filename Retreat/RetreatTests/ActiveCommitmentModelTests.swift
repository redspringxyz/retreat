import Foundation
import RetreatCore
import RetreatIPC
import RetreatStorage
import Testing

@testable import Retreat

/// The main window's behaviour while a Commitment runs (ui-spec §9, ADR 0004,
/// 0005, 0006, 0011, 0015; issue #15 stories 29–41, 46).
@MainActor
struct ActiveCommitmentModelTests {
    // MARK: - Fixtures

    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeModel(
        store: CollectionStore? = nil,
        authority: StubCommitmentAuthorityClient? = nil,
        clock: @escaping @Sendable () -> Date = { Date(timeIntervalSince1970: 1_800_000_000) }
    ) -> (ActiveCommitmentModel, StubCommitmentAuthorityClient, CollectionStore) {
        let store = store ?? SampleCollection.populatedStore()
        let authority = authority ?? StubCommitmentAuthorityClient(clock: clock)
        let model = ActiveCommitmentModel(
            authority: authority,
            collection: store,
            endTimeFormatter: ProjectedEndTimeFormatter(calendar: utcCalendar),
            clock: clock
        )
        return (model, authority, store)
    }

    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_US_POSIX")
        return calendar
    }

    private func activeStatus(
        remaining: TimeInterval = 90 * 60,
        activatedAt: Date? = nil,
        observedAt: Date? = nil,
        scope: Set<Domain> = [Domain("reddit.com")!],
        generation: Int = 1,
        health: CommitmentHealth = .healthy,
        readiness: EnforcementReadinessReport? = nil
    ) -> DaemonStatus {
        let activated = activatedAt ?? start
        let observed = observedAt ?? start
        return DaemonStatus(
            observedAt: observed,
            commitment: .active(
                ActiveCommitmentStatus(
                    activatedAt: activated,
                    scopeGeneration: generation,
                    scope: scope,
                    remainingDuration: remaining,
                    projectedEndTime: ProjectedEndTime(
                        projectingFrom: observed,
                        remainingDuration: remaining
                    ),
                    latestPermittedEndTime: ActivationBoundary(activatedAt: activated)
                        .latestPermittedEndTime,
                    health: health
                )
            ),
            enforcement: health == .degraded ? .degraded(.pathUnverified) : .healthy,
            readiness: readiness
                ?? EnforcementReadinessReport(
                    filterConfigurationIsEnabled: true,
                    validation: .passed,
                    validatedAt: observed
                )
        )
    }

    // MARK: - One truth for the whole window

    /// The window says nothing about enforcement until the daemon has told it
    /// something. "Not yet heard from" is not "idle" (ui-spec §2).
    @Test func beforeTheFirstStatusArrivesTheWindowClaimsNothing() {
        let (model, _, _) = makeModel()

        #expect(model.status == .setupIncomplete)
        #expect(model.commitment == nil)
        #expect(model.status.canStartCommitment == false)
    }

    @Test func oldRepliesAndRetiredDaemonsCannotUndoNewerStatus() {
        let (model, _, _) = makeModel()
        let id = UUID()
        let active = DaemonStatus(observedAt: start, commitment: activeStatus().commitment,
                                  daemonInstanceID: id, statusRevision: 4)
        model.apply(active)
        model.markDisconnected()
        #expect(model.isDegraded)
        #expect(!model.apply(DaemonStatus(observedAt: start, commitment: .idle,
                                         daemonInstanceID: id, statusRevision: 3)))
        #expect(model.isDisconnected)
        #expect(model.isActive)
        model.apply(DaemonStatus(observedAt: start, commitment: .idle,
                                 daemonInstanceID: UUID(), statusRevision: 1))
        #expect(!model.isDisconnected)
        #expect(!model.apply(active))
        #expect(!model.isActive)
    }

    @Test func anActiveStatusBecomesTheWindowsActiveState() throws {
        let (model, _, _) = makeModel()

        model.apply(activeStatus())

        let commitment = try #require(model.commitment)
        #expect(commitment.activatedAt == start)
        #expect(model.status.canStartCommitment == false)
        #expect(model.isActive)
    }

    /// An idle Commitment paired with Degraded enforcement is the fail-open
    /// case: Retreat has stopped blocking. It must never read as a healthy idle
    /// Mac (ADR 0018, stories 69–70).
    @Test func idleWithUnverifiedEnforcementIsNotReportedAsReady() {
        let (model, _, _) = makeModel()

        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .idle,
                enforcement: .degraded(.failedOpen),
                readiness: SampleCollection.validatedReadiness(asOf: start),
                compatibility: DaemonCompatibility()
            )
        )

        #expect(model.status == .enforcementUnverified(.failedOpen))
        #expect(model.status.canStartCommitment == false)
    }

    @Test func idleOnADaemonThatHasNeverValidatedReadsAsSetupIncomplete() {
        let (model, _, _) = makeModel()

        model.apply(DaemonStatus(observedAt: start, commitment: .idle))

        #expect(model.status == .setupIncomplete)
    }

    @Test func aHealthyValidatedIdleDaemonIsTheOnlyThingThatReadsAsReady() {
        let (model, _, _) = makeModel()

        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .idle,
                readiness: SampleCollection.validatedReadiness(asOf: start),
                compatibility: DaemonCompatibility()
            )
        )

        #expect(model.status == .idle)
        #expect(model.status.canStartCommitment)
    }

    // MARK: - The live countdown (ticket 0004's push cadence)

    /// The daemon pushes about once a minute. The countdown runs its own ticker
    /// off the last push, so the number on screen moves every second without a
    /// second opinion about how much time is left.
    @Test func theCountdownRunsLocallyBetweenPushes() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(remaining: 3600))

        #expect(model.remainingText == "1:00:00")

        model.advanceClock(to: start.addingTimeInterval(65))

        #expect(model.remainingText == "58:55")
        #expect(model.remainingDuration == 3600 - 65)
    }

    /// The End Time is the projection of the firm number, so it holds still
    /// while the countdown runs — the tilde is about power-off, not jitter.
    @Test func theProjectedEndTimeIsSteadyWhileTheCountdownRuns() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(remaining: 90 * 60))

        let atPush = model.endTimeText
        model.advanceClock(to: start.addingTimeInterval(120))

        #expect(model.endTimeText == atPush)
    }

    /// "Around" belongs to the projection. The remaining duration is the firm
    /// number, and the two facts beside it — when the Commitment started, and
    /// where the 24-hour boundary sits — cannot move either, so none of the
    /// three hedges (ADR 0004).
    @Test func onlyTheEndTimeIsHedged() throws {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(remaining: 90 * 60))

        let endTime = try #require(model.endTimeText)
        #expect(endTime.hasPrefix("around "))
        #expect(model.remainingText.contains("around") == false)

        let started = try #require(model.startedText)
        #expect(started.contains("around") == false)

        let boundary = try #require(model.boundaryText)
        #expect(boundary.contains("around") == false)
    }

    // MARK: - A projection that moved later (ADR 0015, story 46)

    @Test func aProjectionThatMovedLaterIsExplained() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(remaining: 3600, observedAt: start))

        model.apply(
            activeStatus(remaining: 3600, observedAt: start.addingTimeInterval(8 * 3600))
        )

        #expect(model.projectionMovedLater)

        model.dismissProjectionExplanation()

        #expect(model.projectionMovedLater == false)
    }

    @Test func anOrdinaryPushExplainsNothing() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(remaining: 3600, observedAt: start))

        model.apply(
            activeStatus(remaining: 3600 - 60, observedAt: start.addingTimeInterval(60))
        )

        #expect(model.projectionMovedLater == false)
    }

    // MARK: - Strengthen: add Websites (story 35)

    @Test func addingWebsitesSendsThemAcrossTheSeamAndAdoptsTheNewScope() async throws {
        let (model, authority, _) = makeModel()
        authority.publish(activeStatus(scope: [Domain("reddit.com")!]))
        model.apply(authority.currentStatus)
        model.present(.addWebsites)

        model.toggleCollectionWebsite(Domain("youtube.com")!)
        #expect(model.canConfirmAddWebsites)

        await model.confirmAddWebsites()

        #expect(authority.strengthenRequests == [.websites([Domain("youtube.com")!])])
        let commitment = try #require(model.commitment)
        #expect(commitment.scope.domains.contains(Domain("youtube.com")!))
        #expect(commitment.scope.generation == 2)
        #expect(model.sheet == nil)
    }

    /// A Website the Scope already covers is not an addition, so it never
    /// reaches the daemon and the confirm stays unavailable.
    @Test func aWebsiteAlreadyCoveredByTheScopeIsNotOffered() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(scope: [Domain("reddit.com")!]))
        model.present(.addWebsites)

        let offered = model.websitesAvailableToAdd.map(\.domain.name)

        // Hierarchical coverage: old.reddit.com is already blocked.
        #expect(offered.contains("reddit.com") == false)
        #expect(offered.contains("old.reddit.com") == false)
        #expect(offered.contains("youtube.com"))
        #expect(model.canConfirmAddWebsites == false)
    }

    /// A Website that isn't in the collection can be entered here, and the
    /// normalization is shown before it counts for anything (ADR 0002).
    @Test func aTypedWebsiteIsNormalizedVisiblyBeforeItCounts() throws {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(scope: [Domain("reddit.com")!]))
        model.present(.addWebsites)

        model.typedWebsite = "https://www.tumblr.com/dashboard"
        model.resolveTypedWebsite()

        let addition = try #require(model.typedAddition)
        #expect(addition.resolvedDomain == Domain("tumblr.com")!)
        #expect(model.pendingWebsiteAdditions == [Domain("tumblr.com")!])
    }

    /// The narrow intent is preserved if the user picks it — Retreat never
    /// silently broadens (ADR 0002, story 6).
    @Test func anIntentionalSubdomainCanBeKept() throws {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(scope: [Domain("example.com")!]))
        model.present(.addWebsites)

        model.typedWebsite = "old.tumblr.com"
        model.resolveTypedWebsite()
        #expect(try #require(model.typedAddition).resolvedDomain == Domain("tumblr.com")!)

        model.chooseTypedSubdomain(.narrowerSubdomain)

        #expect(try #require(model.typedAddition).resolvedDomain == Domain("old.tumblr.com")!)
    }

    @Test func aTypedWebsiteAlreadyInScopeSaysSoAndAddsNothing() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(scope: [Domain("reddit.com")!]))
        model.present(.addWebsites)

        model.typedWebsite = "old.reddit.com"
        model.resolveTypedWebsite()
        model.chooseTypedSubdomain(.narrowerSubdomain)

        #expect(model.typedWebsiteProblem == "old.reddit.com is already in this Commitment.")
        #expect(model.pendingWebsiteAdditions.isEmpty)
        #expect(model.canConfirmAddWebsites == false)
    }

    /// A newly entered Website joins the collection too, so it can be reused —
    /// but only once the daemon has accepted the strengthening.
    @Test func aTypedWebsiteJoinsTheCollectionOnlyAfterTheDaemonAccepts() async {
        let (model, authority, store) = makeModel()
        authority.publish(activeStatus(scope: [Domain("reddit.com")!]))
        model.apply(authority.currentStatus)
        model.present(.addWebsites)
        model.typedWebsite = "tumblr.com"
        model.resolveTypedWebsite()

        authority.strengtheningFailure = .daemonUnavailable(detail: "not installed")
        await model.confirmAddWebsites()

        #expect(store.website(for: Domain("tumblr.com")!) == nil)
        #expect(model.commandProblem != nil)
        #expect(model.sheet == .verb(.addWebsites))

        authority.strengtheningFailure = nil
        await model.confirmAddWebsites()

        #expect(store.website(for: Domain("tumblr.com")!) != nil)
    }

    // MARK: - Strengthen: groups inside the sheet (stories 36–37)

    /// Checking a group stages the concrete websites it resolves to, minus
    /// anything already blocked, before anything is confirmed.
    @Test func checkingAGroupStagesItsNotYetBlockedWebsites() throws {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(scope: [Domain("reddit.com")!]))
        model.present(.addWebsites)

        let social = try #require(model.groups.first { $0.name == "Social" })
        model.toggleGroup(social.id)

        #expect(
            model.pendingWebsiteAdditions.map(\.name) == ["instagram.com", "youtube.com"]
        )
        #expect(model.canConfirmAddWebsites)
    }

    /// Resolution happens at the moment of strengthening: an edit made while
    /// the sheet is open is part of what gets resolved — "now" means now
    /// (story 37).
    @Test func groupsAreResolvedAtTheMomentOfStrengthening() async throws {
        let (model, authority, store) = makeModel()
        authority.publish(activeStatus(scope: [Domain("reddit.com")!]))
        model.apply(authority.currentStatus)
        model.present(.addWebsites)

        let news = try #require(model.groups.first { $0.name == "News" })
        model.toggleGroup(news.id)
        store.addWebsite(domain: Domain("ft.com")!)
        try store.addWebsite(Domain("ft.com")!, toGroup: news.id)

        await model.confirmAddWebsites()

        let request = try #require(authority.strengthenRequests.first)
        guard case .websites(let domains) = request else {
            Issue.record("a strengthening travels as concrete websites")
            return
        }
        #expect(domains.contains(Domain("ft.com")!))
        let commitment = try #require(model.commitment)
        #expect(commitment.scope.domains.contains(Domain("ft.com")!))
    }

    @Test func groupsThatAddNothingCannotBeConfirmed() throws {
        let store = SampleCollection.populatedStore()
        let (model, _, _) = makeModel(store: store)

        let social = try #require(store.groups.first { $0.name == "Social" })
        let socialDomains = Set(store.websites(inGroup: social.id).map(\.domain))
        model.apply(activeStatus(scope: socialDomains))
        model.present(.addWebsites)
        model.toggleGroup(social.id)

        #expect(model.pendingWebsiteAdditions.isEmpty)
        #expect(model.canConfirmAddWebsites == false)
    }

    // MARK: - Strengthen: extend the End Time (stories 38–40)

    @Test func extendingMovesTheEndTimeLaterAndAdoptsTheNewOne() async throws {
        let (model, authority, _) = makeModel()
        authority.publish(activeStatus(remaining: 3600))
        model.apply(authority.currentStatus)
        model.present(.extend)

        let hour = try #require(ExtensionOption(minutes: 60))
        model.choose(hour)
        let target = try #require(model.projectedEndTimeAfterExtension)
        #expect(target.date == start.addingTimeInterval(2 * 3600))

        await model.confirmExtension()

        #expect(authority.extensionRequests == [target])
        let commitment = try #require(model.commitment)
        #expect(commitment.remainingDuration(asOf: start) == 2 * 3600)
        #expect(model.sheet == nil)
    }

    /// Repeated extensions are measured against the original activation, never
    /// against the latest one (story 40).
    @Test func repeatedExtensionsStayInsideTheOriginalTwentyFourHours() async throws {
        let (model, authority, _) = makeModel()
        // Activated 22 hours ago with an hour left: 1 hour of room remains.
        let activatedAt = start.addingTimeInterval(-22 * 3600)
        authority.publish(activeStatus(remaining: 3600, activatedAt: activatedAt))
        model.apply(authority.currentStatus)
        model.present(.extend)

        #expect(model.extensionOptions.map(\.minutes) == [15, 30, 60])

        model.choose(try #require(ExtensionOption(minutes: 60)))
        await model.confirmExtension()

        model.present(.extend)
        #expect(model.extensionOptions.isEmpty)
        #expect(model.extensionUnavailableReason != nil)
    }

    /// First half of the defense in depth: the UI refuses a proposal past the
    /// boundary itself, so it never sends one it already knows is out of bounds.
    @Test func theWindowRefusesAProposalPastTheBoundaryWithoutAskingTheDaemon() async throws {
        let (model, authority, _) = makeModel()
        // Activated 23 hours ago with an hour left: no room at all.
        authority.publish(
            activeStatus(remaining: 3600, activatedAt: start.addingTimeInterval(-23 * 3600))
        )
        model.apply(authority.currentStatus)
        model.present(.extend)

        // Reaching past what the surface offered, the way a stale screen could.
        model.choose(try #require(ExtensionOption(minutes: 240)))
        await model.confirmExtension()

        #expect(authority.extensionRequests.isEmpty)
        #expect(model.commandProblem != nil)
    }

    /// The boundary is checked in the UI *and* through the daemon, which is the
    /// authority (acceptance criterion, defense in depth).
    @Test func aDaemonRefusalAtTheBoundaryIsReportedAndChangesNothing() async throws {
        let (model, authority, _) = makeModel()
        authority.publish(activeStatus(remaining: 3600))
        model.apply(authority.currentStatus)
        let before = try #require(model.commitment)

        authority.extensionFailure = .extensionExceedsActivationBoundary(
            latestPermittedEndTime: start.addingTimeInterval(24 * 3600)
        )
        model.present(.extend)
        model.choose(try #require(ExtensionOption(minutes: 30)))
        await model.confirmExtension()

        #expect(authority.extensionRequests.count == 1)
        #expect(model.commandProblem != nil)
        #expect(try #require(model.commitment) == before)
        // Still on the dialog: a refused strengthening is not a silent no-op.
        #expect(model.sheet == .verb(.extend))
    }

    /// When the End Time already sits at the boundary the control does not
    /// vanish — the reason is shown instead (ui-spec §9).
    @Test func atTheBoundaryTheReasonIsShownRatherThanTheControlDisappearing() throws {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(remaining: 24 * 3600))

        #expect(model.extensionOptions.isEmpty)
        let reason = try #require(model.extensionUnavailableReason)
        #expect(reason.contains("24-hour limit"))
        #expect(model.canConfirmExtension == false)
    }

    // MARK: - Strengthening is not gated on enforcement readiness

    /// The one-way rule outranks the readiness check: a Commitment that is
    /// already running can always be made stricter, even on a daemon that has
    /// validated nothing and is reporting Degraded (merged in PR #41).
    @Test func strengtheningWorksWhileDegradedAndUnvalidated() async throws {
        let (model, authority, _) = makeModel()
        authority.publish(
            activeStatus(
                scope: [Domain("reddit.com")!],
                health: .degraded,
                readiness: EnforcementReadinessReport()
            )
        )
        model.apply(authority.currentStatus)
        model.present(.addWebsites)
        model.toggleCollectionWebsite(Domain("youtube.com")!)

        await model.confirmAddWebsites()

        #expect(model.commandProblem == nil)
        #expect(try #require(model.commitment).scope.domains.contains(Domain("youtube.com")!))
    }

    // MARK: - Start → strengthen routing (ADR 0006, story 30)

    @Test func theStrengthenSurfaceOnlyOpensWhileACommitmentIsRunning() {
        let (model, _, _) = makeModel()

        model.presentStrengthen()
        #expect(model.sheet == nil)

        model.apply(activeStatus())
        model.presentStrengthen()

        #expect(model.sheet == .verb(.addWebsites))
    }

    @Test func openingAStrengthenSurfaceClearsWhateverTheLastOneWasHolding() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus(scope: [Domain("reddit.com")!]))

        model.present(.addWebsites)
        model.toggleCollectionWebsite(Domain("youtube.com")!)
        model.present(.extend)
        model.present(.addWebsites)

        #expect(model.pendingWebsiteAdditions.isEmpty)
        #expect(model.chosenGroups.isEmpty)
    }

    // MARK: - Expiry (decision #7, ADR 0011)

    @Test func expiryShowsOneQuietAcknowledgmentAndThenIdle() {
        let (model, _, _) = makeModel()
        model.apply(activeStatus())

        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .expired(endedAt: start),
                readiness: SampleCollection.validatedReadiness(asOf: start),
                compatibility: DaemonCompatibility()
            )
        )

        #expect(model.isShowingExpiryAcknowledgment)
        #expect(model.commitment == nil)

        model.acknowledgeExpiry()

        #expect(model.isShowingExpiryAcknowledgment == false)
        #expect(model.status == .idle)
    }

    /// The ending beat is not an opening. Until it resolves, the window has not
    /// yet re-read whether this Mac can take on a Commitment at all, so it does
    /// not offer to start one (ADR 0014).
    @Test func theEndingBeatDoesNotOfferToStartAnother() {
        let (model, _, _) = makeModel()
        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .expired(endedAt: start),
                enforcement: .degraded(.failedOpen)
            )
        )

        #expect(model.status.canStartCommitment == false)
        // And it says why, rather than leaving a dead control (ui-spec §2).
        #expect(EnforcementRibbon.startUnavailableReason(for: model.status) != nil)
    }

    /// Once acknowledged, the window shows whatever the daemon says about a Mac
    /// with no Commitment on it — which is not automatically "Ready".
    @Test func anAcknowledgedExpiryOnAnUnverifiedDaemonDoesNotClaimReady() {
        let (model, _, _) = makeModel()
        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .expired(endedAt: start),
                enforcement: .degraded(.failedOpen),
                readiness: SampleCollection.validatedReadiness(asOf: start),
                compatibility: DaemonCompatibility()
            )
        )

        model.acknowledgeExpiry()

        #expect(model.status == .enforcementUnverified(.failedOpen))
    }

    @Test func aNewCommitmentClearsTheExpiryAcknowledgment() {
        let (model, _, _) = makeModel()
        model.apply(
            DaemonStatus(observedAt: start, commitment: .expired(endedAt: start))
        )
        model.acknowledgeExpiry()

        model.apply(activeStatus(observedAt: start.addingTimeInterval(60)))

        #expect(model.hasAcknowledgedExpiry == false)
        #expect(model.isActive)
    }

    /// The moment waits for the user — nothing dismisses it on their behalf
    /// (ux-overhaul wireframes).
    @Test func theExpiryMomentWaitsUntilDismissed() {
        let (model, _, _) = makeModel()
        model.apply(
            DaemonStatus(
                observedAt: start,
                commitment: .expired(endedAt: start),
                readiness: SampleCollection.validatedReadiness(asOf: start),
                compatibility: DaemonCompatibility()
            )
        )

        #expect(model.isShowingExpiryAcknowledgment)
        #expect(!model.hasAcknowledgedExpiry)

        model.acknowledgeExpiry()

        #expect(model.hasAcknowledgedExpiry)
        #expect(!model.isShowingExpiryAcknowledgment)
    }

    /// The dismissal has to outlive this process. The expired tombstone lives
    /// in the daemon, so Done reports the acknowledgment there — an app-side
    /// flag alone meant every relaunch, however long after the End Time,
    /// opened on "Your Commitment ended" again.
    @Test func acknowledgingExpiryReportsTheDismissalToTheAuthority() async throws {
        let (model, authority, _) = makeModel()
        authority.publish(
            DaemonStatus(
                observedAt: start,
                commitment: .expired(endedAt: start),
                readiness: SampleCollection.validatedReadiness(asOf: start),
                compatibility: DaemonCompatibility()
            )
        )
        await model.refresh()
        #expect(model.isShowingExpiryAcknowledgment)

        model.acknowledgeExpiry()

        try await pollUntil { authority.expiryAcknowledgments == 1 }
        try await pollUntil { authority.currentStatus.commitment == .idle }
        // And the model adopted the authority's answer, not just its own flag.
        try await pollUntil { model.status == .idle }
    }

    // MARK: - Live updates through the status subscription (tickets 0003, 0014)

    @Test func theModelAdoptsStatusPushedByTheAuthority() async throws {
        let (model, authority, _) = makeModel()
        let session = DaemonSession(
            authority: authority,
            adopt: { [model] in model.apply($0) },
            reconnectionInterval: .milliseconds(5)
        )
        let subscription = Task { await session.run() }
        defer { subscription.cancel() }

        authority.publish(activeStatus(scope: [Domain("reddit.com")!]))

        try await pollUntil { model.isActive }
        #expect(try #require(model.commitment).scope.domains == [Domain("reddit.com")!])

        authority.expire(at: start.addingTimeInterval(90 * 60))

        try await pollUntil { model.isShowingExpiryAcknowledgment }
    }

    @Test func refreshAdoptsTheAuthoritysCurrentAnswer() async throws {
        let (model, authority, _) = makeModel()
        authority.publish(activeStatus())

        await model.refresh()

        #expect(model.isActive)
    }

}
