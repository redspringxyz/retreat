import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The three-step setup flow (ticket 0012, ADR 0014, ux-overhaul wireframes).
///
/// The acceptance criteria are mostly *negative* — no skip anywhere, the gate
/// cannot lift without a real pass, a stored position cannot outlive the state
/// it described — so most of these tests try to break out of the flow and fail
/// to.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
struct OnboardingFlowTests {
    // MARK: - Building the flow

    /// Everything a flow is made of, so a test can reach in and drive macOS's
    /// half of it.
    struct Flow {
        let model: OnboardingModel
        let systemExtension: StubSystemExtensionApproval
        let backgroundItem: StubBackgroundItemApproval
        let settings: RecordedSystemSettings
        let enforcement: StubEnforcementStatusSource
        let launchAtLogin: StubLaunchAtLogin
        let closes: Closes
    }

    /// How many times the flow asked to be dismissed.
    final class Closes {
        private(set) var count = 0
        func record() { count += 1 }
    }

    func flow(
        systemExtension: PrivilegedComponentApproval = .notRequested,
        backgroundItem: PrivilegedComponentApproval = .notRequested,
        outcome: EnforcementTestOutcome = .passed,
        status: EnforcementStatus = .setupIncomplete,
        test: (any EnforcementTesting)? = nil,
        recheckLinger: Duration = .seconds(60),
        approvedBeat: Duration = .zero
    ) -> Flow {
        let extensionApproval = StubSystemExtensionApproval(approval: systemExtension)
        let itemApproval = StubBackgroundItemApproval(approval: backgroundItem)
        let openings = RecordedSystemSettings()
        let enforcement = StubEnforcementStatusSource(status: status)
        let launchAtLogin = StubLaunchAtLogin()
        let closes = Closes()

        return Flow(
            model: OnboardingModel(
                systemExtension: extensionApproval,
                backgroundItem: itemApproval,
                enforcementTest: test ?? StubEnforcementTest(outcome: outcome),
                enforcement: enforcement,
                settings: openings,
                launchAtLogin: launchAtLogin,
                recheckLinger: recheckLinger,
                approvedBeat: approvedBeat,
                refreshEnforcement: { enforcement.status = .idle },
                onClose: closes.record
            ),
            systemExtension: extensionApproval,
            backgroundItem: itemApproval,
            settings: openings,
            enforcement: enforcement,
            launchAtLogin: launchAtLogin,
            closes: closes
        )
    }

    /// A flow whose system extension answers the way the real activator does —
    /// on a turn after the request, through the observer rather than inside the
    /// call.
    func deferredFlow(
        systemExtension: DeferredSystemExtensionApproval,
        backgroundItem: PrivilegedComponentApproval = .approved,
        recheckLinger: Duration = .seconds(60)
    ) -> OnboardingModel {
        OnboardingModel(
            systemExtension: systemExtension,
            backgroundItem: StubBackgroundItemApproval(approval: backgroundItem),
            enforcementTest: StubEnforcementTest(outcome: .passed),
            enforcement: StubEnforcementStatusSource(status: .setupIncomplete),
            settings: RecordedSystemSettings(),
            launchAtLogin: StubLaunchAtLogin(),
            recheckLinger: recheckLinger
        )
    }

    /// A flow standing on the test step with both approvals granted.
    func approvedFlow(outcome: EnforcementTestOutcome = .passed) -> Flow {
        let flow = flow(systemExtension: .approved, backgroundItem: .approved, outcome: outcome)
        flow.model.begin()
        return flow
    }

    // MARK: - The gate: no way past the test

    @Test("The flow cannot finish without a passing end-to-end test")
    func finishingIsUnreachableWithoutAPass() async {
        let flow = approvedFlow(outcome: .didNotPass(.connectionNotDropped))
        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.model.step == .enforcementTest)
        #expect(!flow.model.canFinish)

        // Every forward-looking call there is, tried from a did-not-pass. None
        // of them is a way through.
        flow.model.continueFromWelcome()
        flow.model.finish()

        #expect(flow.model.step == .enforcementTest)
        #expect(flow.closes.count == 0)
    }

    @Test("A passing test is what makes the ready state finishable, and nothing else is")
    func aPassOpensTheReadyState() async {
        let flow = approvedFlow()
        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.model.test == .passed)
        #expect(flow.model.canFinish)

        flow.model.finish()
        #expect(flow.closes.count == 1)
    }

    /// The gate is the daemon's readiness, not this flow's opinion of itself.
    @Test("A pass is reported to the daemon-backed status, which is what lifts the gate")
    func aPassRefreshesTheStatusTheGateReads() async {
        let flow = approvedFlow()
        #expect(flow.enforcement.status == .setupIncomplete)

        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.enforcement.status == .idle)
    }

    @Test("A did-not-pass leaves the gate exactly where it was")
    func aDidNotPassLeavesTheGateDown() async {
        let flow = approvedFlow(outcome: .didNotPass(.networkUnavailable))
        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.enforcement.status == .setupIncomplete)
    }

    @Test("Closing the flow is not finishing it: nothing is proven and nothing lifts")
    func closingIsNotFinishing() {
        let flow = flow()
        flow.model.begin()
        flow.model.close()

        #expect(flow.closes.count == 1)
        #expect(flow.enforcement.status == .setupIncomplete)
        #expect(flow.model.test == .notRun)
    }

    // MARK: - Resumability, from detected state

    @Test("A Mac that has never been asked opens at the welcome")
    func aFreshMacOpensAtTheWelcome() {
        let flow = flow()
        flow.model.begin()

        #expect(flow.model.step == .welcome)
    }

    @Test("A Mac partway through the hand-off resumes at the approvals, not the welcome")
    func aPartwayMacResumesAtTheApprovals() {
        for approvals in [
            (PrivilegedComponentApproval.waiting, PrivilegedComponentApproval.notRequested),
            (.approved, .waiting),
            (.needsRecovery(.notAllowed), .approved),
            (.notRequested, .approved),
        ] {
            let flow = flow(systemExtension: approvals.0, backgroundItem: approvals.1)
            flow.model.begin()

            #expect(flow.model.step == .installAndAuthorize)
        }
    }

    @Test("Both components approved but nothing proven resumes at the test")
    func bothApprovedResumesAtTheTest() {
        let flow = flow(systemExtension: .approved, backgroundItem: .approved)
        flow.model.begin()

        #expect(flow.model.step == .enforcementTest)
    }

    @Test("A daemon already holding a passing check resumes straight onto the ready state")
    func aProvenMacResumesAtReady() {
        let flow = flow(
            systemExtension: .approved,
            backgroundItem: .approved,
            status: .idle
        )
        flow.model.begin()

        // The pass is the daemon's; the flow shows the ready state rather than
        // re-proving what the daemon already holds.
        #expect(flow.model.step == .enforcementTest)
        #expect(flow.model.test == .passed)
        #expect(flow.model.canFinish)
    }

    /// The resumption rule itself, over every combination — the ticket asks for
    /// the step to come from *detected* state rather than a stored index, so
    /// the function that decides it is worth pinning on its own.
    @Test("Resumption reads the components, never a remembered position")
    func resumptionIsDerivedFromDetection() {
        for systemExtension in PrivilegedComponentApproval.allSampleApprovals {
            for backgroundItem in PrivilegedComponentApproval.allSampleApprovals {
                var approvals = PrivilegedComponentApprovals()
                approvals[.systemExtension] = systemExtension
                approvals[.backgroundItem] = backgroundItem

                let unproven = OnboardingResumption.step(
                    approvals: approvals,
                    hasProvenEnforcement: false
                )
                let proven = OnboardingResumption.step(
                    approvals: approvals,
                    hasProvenEnforcement: true
                )

                if approvals.allAreApproved {
                    #expect(unproven == .enforcementTest)
                    #expect(proven == .enforcementTest)
                } else {
                    // Never the test step, however recently something was
                    // proven: a component that is no longer approved is the
                    // App Map's "privileged components lost" re-entry.
                    #expect(unproven == proven)
                    #expect(unproven != .enforcementTest)
                }
            }
        }
    }

    // MARK: - Live detection

    @Test("An approval granted in System Settings advances the step with no click here")
    func approvalGrantedElsewhereAdvancesTheStep() {
        let flow = flow()
        flow.model.begin()
        flow.model.continueFromWelcome()
        #expect(flow.model.step == .installAndAuthorize)

        flow.systemExtension.approval = .approved
        flow.backgroundItem.approval = .approved
        flow.model.refreshApprovals()

        #expect(flow.model.step == .enforcementTest)
    }

    /// The wireframes' "Both approved ✓" beat: with a real beat, the second
    /// approval landing holds step 2 briefly rather than vanishing while the
    /// person is still looking at System Settings.
    @Test("The second approval holds a brief both-approved beat before advancing")
    func theBothApprovedBeatHoldsBeforeAdvancing() async throws {
        let flow = flow(approvedBeat: .milliseconds(1))
        flow.model.begin()
        flow.model.continueFromWelcome()

        flow.systemExtension.approval = .approved
        flow.backgroundItem.approval = .approved
        flow.model.refreshApprovals()

        // Still on the approvals, showing the beat…
        #expect(flow.model.step == .installAndAuthorize)
        #expect(flow.model.isShowingBothApproved)

        // …and then the flow moves on its own.
        try await pollUntil { flow.model.step == .enforcementTest }
    }

    /// An approval revoked during the beat cancels the advance it scheduled —
    /// the step must never land on the test with a component that is gone.
    @Test("Losing an approval during the beat cancels the advance")
    func losingAnApprovalDuringTheBeatCancelsTheAdvance() async throws {
        let flow = flow(approvedBeat: .milliseconds(1))
        flow.model.begin()
        flow.model.continueFromWelcome()

        flow.systemExtension.approval = .approved
        flow.backgroundItem.approval = .approved
        flow.model.refreshApprovals()
        #expect(flow.model.isShowingBothApproved)

        flow.backgroundItem.approval = .waiting
        flow.model.refreshApprovals()
        #expect(!flow.model.isShowingBothApproved)

        // Give the cancelled beat every chance to fire wrongly.
        try? await Task.sleep(for: .milliseconds(30))
        #expect(flow.model.step == .installAndAuthorize)
    }

    @Test("The extension's own observer flips the row without the checklist being polled")
    func theExtensionObserverFlipsTheRow() async throws {
        let flow = flow(systemExtension: .waiting, backgroundItem: .approved)
        flow.model.begin()
        #expect(flow.model.step == .installAndAuthorize)

        flow.systemExtension.approval = .approved

        // The observer hops to the main actor, so the flip lands on a later
        // turn rather than inside the assignment.
        try await pollUntil { flow.model.step == .enforcementTest }
    }

    @Test("Revoking an approval later re-enters at the approvals and discards the pass")
    func revokingAnApprovalReEntersAtStepTwo() async {
        let flow = approvedFlow()
        await flow.model.runEnforcementTestIfNeeded()
        #expect(flow.model.canFinish)

        flow.backgroundItem.approval = .waiting
        flow.model.refreshApprovals()

        #expect(flow.model.step == .installAndAuthorize)
        // The verdict was established against components this Mac no longer
        // has. Keeping it would be resting on evidence known to be out of date.
        #expect(flow.model.test == .notRun)
    }

    @Test("Retreat asks macOS once, not on every redraw")
    func approvalsAreAskedForOnce() {
        let flow = flow()
        flow.model.begin()
        flow.model.continueFromWelcome()

        flow.model.requestApprovals()
        flow.model.requestApprovals()

        #expect(flow.systemExtension.requests == 1)
        #expect(flow.backgroundItem.requests == 1)

        // Try again is the one thing that asks afresh.
        flow.model.tryApprovalsAgain()
        #expect(flow.systemExtension.requests == 2)
    }

    @Test("Opening at the approvals asks macOS straight away")
    func resumingAtTheApprovalsAsksImmediately() {
        let flow = flow(systemExtension: .waiting)
        flow.model.begin()

        #expect(flow.model.step == .installAndAuthorize)
        #expect(flow.systemExtension.requests == 1)
    }

    @Test("Nothing is asked of macOS while the welcome is on screen")
    func theWelcomeAsksForNothing() {
        let flow = flow()
        flow.model.begin()

        #expect(flow.model.step == .welcome)
        #expect(flow.systemExtension.requests == 0)
        #expect(flow.backgroundItem.requests == 0)
    }

    // MARK: - The recovery panel and the deep link

    @Test("A stuck component produces one recovery panel, in checklist order")
    func oneRecoveryPanelAtATime() {
        let flow = flow(
            systemExtension: .needsRecovery(.notAllowed),
            backgroundItem: .needsRecovery(.appNotInApplications)
        )
        flow.model.begin()

        let recovery = flow.model.recovery
        #expect(recovery?.component == .systemExtension)
        #expect(recovery?.obstacle == .notAllowed)
    }

    @Test("No recovery panel when nothing is stuck")
    func noPanelWhenNothingIsStuck() {
        let flow = flow(systemExtension: .waiting, backgroundItem: .approved)
        flow.model.begin()

        #expect(flow.model.recovery == nil)
    }

    @Test("The deep link lands on the pane the stuck component is actually in")
    func theDeepLinkFollowsTheObstacle() {
        let denied = flow(systemExtension: .needsRecovery(.notAllowed), backgroundItem: .approved)
        denied.model.begin()
        denied.model.openSystemSettings()
        #expect(denied.settings.opened == [.loginItemsAndExtensions])

        let item = flow(systemExtension: .approved, backgroundItem: .needsRecovery(.notAllowed))
        item.model.begin()
        item.model.openSystemSettings()
        #expect(item.settings.opened == [.loginItemsAndExtensions])
    }

    @Test("The deep link is offered even when nothing is stuck")
    func theDeepLinkIsPersistent() {
        let flow = flow(systemExtension: .waiting, backgroundItem: .waiting)
        flow.model.begin()

        #expect(flow.model.offersSystemSettings)
        flow.model.openSystemSettings()
        #expect(flow.settings.opened == [.loginItemsAndExtensions])
    }

    /// A pane that cannot help is worse than no button: the recovery for an app
    /// outside /Applications is to move it, and System Settings has nothing to
    /// do with that.
    @Test("Obstacles System Settings cannot fix offer no pane")
    func obstaclesWithoutAPaneOfferNone() {
        for obstacle in [PrivilegedComponentObstacle.appNotInApplications, .restartRequired] {
            let recovery = PrivilegedComponentRecovery(
                component: .systemExtension,
                obstacle: obstacle
            )
            #expect(recovery.destination == nil)
            #expect(recovery.openTitle == nil)
        }
    }

    /// The persistent footer used to keep offering System Settings underneath a
    /// panel whose fix is in the Finder — and the pane it offered was the one
    /// with nothing about Retreat in it, which is where the walkthrough in issue
    /// #55 was spent. A button to the wrong place is worse than no button.
    @Test("The persistent deep link goes quiet when the shown recovery has no pane")
    func theFooterOffersNoPaneWhenTheRecoveryHasNone() {
        for obstacle in [PrivilegedComponentObstacle.appNotInApplications, .restartRequired] {
            let flow = flow(systemExtension: .needsRecovery(obstacle), backgroundItem: .waiting)
            flow.model.begin()

            #expect(flow.model.settingsDestination == nil)
            #expect(!flow.model.offersSystemSettings)

            // And pressing it, if something ever did, opens nothing.
            flow.model.openSystemSettings()
            #expect(flow.settings.opened.isEmpty)
        }
    }

    // MARK: - Try again

    /// The dead-button report. Detection never stopped, so asking again usually
    /// changes nothing — and a person pressing a button that changes nothing at
    /// all has every reason to think it is broken (issue #55).
    @Test("Try again says it ran, even when macOS gives the same answer")
    func tryAgainAcknowledgesAnUnchangedAnswer() {
        let flow = flow(systemExtension: .needsRecovery(.notAllowed), backgroundItem: .approved)
        flow.model.begin()
        #expect(flow.model.recheck == nil)

        flow.model.tryApprovalsAgain()

        #expect(flow.model.recheck == .answerUnchanged)
        // And it is still not an assertion: nothing moved, nothing was approved.
        #expect(flow.model.recovery?.obstacle == .notAllowed)
        #expect(flow.model.step == .installAndAuthorize)
        #expect(!flow.model.approvals.allAreApproved)
    }

    @Test("Try again says so differently when macOS has changed its mind")
    func tryAgainAcknowledgesAChangedAnswer() {
        let flow = flow(systemExtension: .needsRecovery(.notAllowed), backgroundItem: .waiting)
        flow.model.begin()

        // macOS granted it between the press and the answer.
        flow.systemExtension.approval = .approved
        flow.model.tryApprovalsAgain()

        #expect(flow.model.recheck == .answerChanged)
    }

    @Test("The acknowledgment is transient rather than a line that stays for good")
    func theAcknowledgmentFades() async throws {
        let flow = flow(
            systemExtension: .needsRecovery(.notAllowed),
            backgroundItem: .approved,
            recheckLinger: .milliseconds(1)
        )
        flow.model.begin()
        flow.model.tryApprovalsAgain()
        #expect(flow.model.recheck != nil)

        try await pollUntil { flow.model.recheck == nil }
    }

    /// The beat belongs to the panel it was left on. A *different* panel taking
    /// that place means it is describing a screen nobody is looking at any more.
    @Test("A different obstacle taking the panel clears the acknowledgment")
    func aDifferentPanelClearsTheAcknowledgment() {
        let flow = flow(systemExtension: .needsRecovery(.notAllowed), backgroundItem: .waiting)
        flow.model.begin()
        flow.model.tryApprovalsAgain()
        #expect(flow.model.recheck == .answerUnchanged)

        flow.systemExtension.approval = .needsRecovery(.restartRequired)
        flow.model.refreshApprovals()

        #expect(flow.model.recheck == nil)
    }

    /// And the approval landing ends it too: there is no panel left for it to be
    /// about.
    @Test("The approval it was about being granted clears the acknowledgment")
    func aGrantedApprovalClearsTheAcknowledgment() {
        let flow = flow(systemExtension: .needsRecovery(.notAllowed), backgroundItem: .approved)
        flow.model.begin()
        flow.model.tryApprovalsAgain()
        #expect(flow.model.recheck == .answerUnchanged)

        flow.systemExtension.approval = .approved
        flow.model.refreshApprovals()

        #expect(flow.model.recheck == nil)
        #expect(flow.model.recovery == nil)
    }

    /// The regression from issue #59, in the shape macOS actually produces it.
    ///
    /// `activate()` does not answer inside the press: the row goes to `waiting`
    /// on a later turn and the refusal puts *the same* panel back after that. The
    /// old rule — a row moving clears the beat — fired on the first half of that
    /// round trip, so the acknowledgment lasted about one runloop pass however
    /// long its linger was. The stubs elsewhere in this suite answer
    /// synchronously and cannot see it.
    @Test("The acknowledgment survives macOS answering later with the same obstacle")
    func theAcknowledgmentSurvivesTheRoundTripToTheSameObstacle() async throws {
        let obstacle = PrivilegedComponentObstacle.extensionNotFound(code: 4)
        let macOS = DeferredSystemExtensionApproval(approval: .needsRecovery(obstacle))
        let model = deferredFlow(systemExtension: macOS)

        model.begin()
        #expect(try #require(model.recovery).obstacle == obstacle)

        model.tryApprovalsAgain()
        #expect(model.recheck == .answerUnchanged)

        // Half one: macOS acknowledges the request, the row leaves the panel for
        // `waiting`, and the panel is briefly gone. This is where the beat died.
        macOS.answer(.waiting)
        try await pollUntil { model.approvals[.systemExtension] == .waiting }
        #expect(model.recheck == .answerUnchanged)

        // Half two: the refusal lands and the same panel comes back.
        macOS.answer(.needsRecovery(obstacle))
        try await pollUntil { model.recovery?.obstacle == obstacle }
        #expect(model.recheck == .answerUnchanged)

        // Still a report, after all that: nothing was approved and the step has
        // not moved.
        #expect(!model.approvals.allAreApproved)
        #expect(model.step == .installAndAuthorize)
    }

    // MARK: - The test step

    @Test("Arriving at the test step runs the check without being asked")
    func theTestRunsOnArrival() async {
        let flow = approvedFlow()
        #expect(flow.model.test == .notRun)

        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.model.test == .passed)
    }

    @Test("A did-not-pass names the cause and offers a retry")
    func aDidNotPassNamesTheCause() async throws {
        for obstacle in EnforcementTestObstacle.allCases {
            let flow = approvedFlow(outcome: .didNotPass(obstacle))
            await flow.model.runEnforcementTestIfNeeded()

            #expect(try #require(flow.model.test.obstacle) == obstacle)
            #expect(!OnboardingCopy.cause(obstacle).isEmpty)
            #expect(!flow.model.canFinish)
        }
    }

    @Test("Retrying runs the check again rather than remembering the last answer")
    func retryingRunsTheCheckAgain() async {
        let counting = CountingEnforcementTest(outcome: .didNotPass(.inconclusive))
        let flow = flow(
            systemExtension: .approved,
            backgroundItem: .approved,
            test: counting
        )
        flow.model.begin()

        await flow.model.runEnforcementTestIfNeeded()
        await flow.model.runEnforcementTest()
        await flow.model.runEnforcementTest()

        #expect(counting.runs == 3)
    }

    @Test("A cause that points at an approval offers the way back to step 2")
    func approvalCausesOfferTheWayBack() async {
        let flow = approvedFlow(outcome: .didNotPass(.extensionNotApproved))
        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.model.offersApprovalReview)

        flow.model.reviewApprovals()
        #expect(flow.model.step == .installAndAuthorize)
        #expect(flow.model.test == .notRun)
    }

    @Test("A cause that does not point at an approval offers only the retry")
    func otherCausesOfferOnlyRetry() async {
        for obstacle in EnforcementTestObstacle.allCases where !obstacle.pointsAtAnApproval {
            let flow = approvedFlow(outcome: .didNotPass(obstacle))
            await flow.model.runEnforcementTestIfNeeded()

            #expect(!flow.model.offersApprovalReview)
        }
    }

    @Test("The test cannot be run from a step that is not the test step")
    func theTestBelongsToItsStep() async {
        let flow = flow()
        flow.model.begin()
        #expect(flow.model.step == .welcome)

        await flow.model.runEnforcementTest()
        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.model.test == .notRun)
    }

    // MARK: - Done

    @Test("Launch at login is off to begin with and is the flow's only preference")
    func launchAtLoginIsOffByDefault() async {
        let flow = approvedFlow()
        await flow.model.runEnforcementTestIfNeeded()

        #expect(flow.model.offersLaunchAtLogin)
        #expect(!flow.model.launchesAtLogin)

        flow.model.launchesAtLogin = true
        #expect(flow.launchAtLogin.launchesAtLogin)
    }

    @Test("A preference macOS refused is repeated rather than shown as taken")
    func aRefusedPreferenceIsSaidOutLoud() {
        let flow = flow()
        flow.launchAtLogin.loginItemProblem = SettingsCopy.loginItemRefused

        #expect(flow.model.launchAtLoginProblem == SettingsCopy.loginItemRefused)
    }

    // MARK: - Doubles

    /// A system-extension source with the real activator's *timing*: a request is
    /// taken and answered by nobody, and each of macOS's answers arrives when
    /// ``answer(_:)`` says so, reaching the flow through the observer.
    ///
    /// ``StubSystemExtensionApproval`` answers inside the call that asks, which
    /// no real activation does — `OSSystemExtensionRequest` reports `.requesting`
    /// and then its outcome on the delegate's queue, and the flow's observer hops
    /// to the main actor on top of that. Issue #59 lived entirely in the gap
    /// between those turns.
    @MainActor
    final class DeferredSystemExtensionApproval: SystemExtensionApproving {
        private(set) var approval: PrivilegedComponentApproval
        private(set) var requests = 0

        private var observers: [@Sendable (PrivilegedComponentApproval) -> Void] = []

        init(approval: PrivilegedComponentApproval = .notRequested) {
            self.approval = approval
        }

        func observeApproval(
            _ observer: @escaping @Sendable (PrivilegedComponentApproval) -> Void
        ) {
            observers.append(observer)
            observer(approval)
        }

        /// Takes the request and reports nothing. macOS answers on its own
        /// schedule, which is what ``answer(_:)`` stands in for.
        func requestApproval() {
            requests += 1
        }

        /// One answer from macOS. The flow's observer queues a hop, so the row
        /// moves on a turn after this one rather than inside it.
        func answer(_ approval: PrivilegedComponentApproval) {
            self.approval = approval
            for observer in observers { observer(approval) }
        }
    }

    /// A test that counts its runs, for the retry assertions.
    final class CountingEnforcementTest: EnforcementTesting, @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        let outcome: EnforcementTestOutcome

        init(outcome: EnforcementTestOutcome) {
            self.outcome = outcome
        }

        var runs: Int { lock.withLock { count } }

        func runEnforcementTest() async -> EnforcementTestOutcome {
            lock.withLock { count += 1 }
            return outcome
        }
    }
}
