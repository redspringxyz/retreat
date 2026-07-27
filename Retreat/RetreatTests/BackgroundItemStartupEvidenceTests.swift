import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Issues #79 and #93: a background item whose registration macOS reports as
/// `enabled`, whose program is on disk in this bundle, and which still does
/// not answer.
///
/// Three observations on 2026-07-26/27, and each time Retreat said the item
/// "may not be approved yet" — sending someone to a switch that was already on.
/// A fourth, log-proven on 2026-07-27 (issue #93), showed the state can follow
/// a plain uninstall → reinstall and that re-bootstrapping the registration
/// clears it. These tests pin the pieces of the fix: the evidence that tells
/// the situations apart, the limit on what that evidence is allowed to claim,
/// and the one automatic repair the evidence is allowed to trigger — once,
/// only in the corroborated state, falling through honestly.
@MainActor
struct BackgroundItemStartupEvidenceTests {
    // MARK: - What the evidence weighs

    /// Both facts, and only both. Either one alone leaves the diagnosis where it
    /// was — which is the ordering trap issue #79's second comment names:
    /// `enabled` was exactly the answer that hid the problem.
    @Test("Only an approved registration and a program on disk narrow anything")
    func bothFactsAreRequired() {
        #expect(
            BackgroundItemStartupEvidence.weighing(registration: .enabled, programIsPresent: true)
                == .approvedAndProgramPresent
        )
        #expect(
            BackgroundItemStartupEvidence.weighing(registration: .enabled, programIsPresent: false)
                == .narrowsNothing
        )

        for state in [
            DaemonRegistration.State.awaitingApproval, .notRegistered, .notFound,
        ] {
            #expect(
                BackgroundItemStartupEvidence.weighing(
                    registration: state,
                    programIsPresent: true
                ) == .narrowsNothing,
                "\(state) is already an explanation; it must not be narrowed past"
            )
        }
    }

    // MARK: - What it is allowed to narrow

    /// Unreachable, corroborated, becomes the named state. Nothing else does.
    @Test("Only the unreachable answer is narrowed, and only by both facts")
    func onlyUnreachableIsNarrowed() {
        #expect(
            EnforcementTestObstacle.daemonUnavailable.narrowed(by: .approvedAndProgramPresent)
                == .daemonApprovedButNotRunning
        )
        #expect(
            EnforcementTestObstacle.daemonUnavailable.narrowed(by: .narrowsNothing)
                == .daemonUnavailable
        )

        // Silence after the request was accepted is not narrowed: something took
        // that request, so "it never started" would be a claim Retreat cannot
        // back (issue #76 named that state, and it keeps its own sentence).
        #expect(
            EnforcementTestObstacle.daemonDidNotAnswer.narrowed(by: .approvedAndProgramPresent)
                == .daemonDidNotAnswer
        )
        #expect(
            EnforcementTestObstacle.daemonNotAuthorized.narrowed(by: .approvedAndProgramPresent)
                == .daemonNotAuthorized
        )
        #expect(
            EnforcementTestObstacle.networkUnavailable.narrowed(by: .approvedAndProgramPresent)
                == .networkUnavailable
        )
    }

    /// One rule, two vocabularies. Onboarding and activation read the same
    /// evidence, so they must not reach different conclusions from it
    /// (ui-spec §2 principle 6).
    @Test("Onboarding and activation narrow the same evidence the same way")
    func bothVocabulariesAgree() {
        #expect(
            ActivationRefusalCause.daemonUnavailable.narrowed(by: .approvedAndProgramPresent)
                == .daemonApprovedButNotRunning
        )
        #expect(
            ActivationRefusalCause.daemonUnavailable.narrowed(by: .narrowsNothing)
                == .daemonUnavailable
        )
        #expect(
            ActivationRefusalCause.daemonDidNotAnswer.narrowed(by: .approvedAndProgramPresent)
                == .daemonDidNotAnswer
        )
        #expect(
            ActivationRefusalCause.connectionNotAuthorized.narrowed(by: .approvedAndProgramPresent)
                == .connectionNotAuthorized
        )
    }

    // MARK: - Through the two surfaces

    @Test("The enforcement test names the state when the evidence supports it")
    func theTestNamesTheState() async {
        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")

        let corroborated = await DaemonEnforcementTest(
            authority: authority,
            backgroundItem: { .approvedAndProgramPresent },
            rebootstrap: {}
        ).runEnforcementTest()
        #expect(corroborated == .didNotPass(.daemonApprovedButNotRunning))
        #expect(corroborated.state.didPass == false)

        let bare = await DaemonEnforcementTest(
            authority: authority,
            backgroundItem: { .narrowsNothing },
            rebootstrap: {}
        ).runEnforcementTest()
        #expect(bare == .didNotPass(.daemonUnavailable))
    }

    /// The approval is the one thing already established here, so the quieter
    /// route back to the checklist is not offered beside the retry — it would
    /// lead to a row that already reads "approved".
    @Test("The named state points at no approval")
    func theNamedStatePointsAtNoApproval() {
        #expect(EnforcementTestObstacle.daemonApprovedButNotRunning.pointsAtAnApproval == false)
    }

    @Test("The activation readiness check refuses with the same named cause")
    func activationRefusesWithTheSameCause() async throws {
        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")

        let readiness = await DaemonEnforcementReadinessChecker(
            authority: authority,
            backgroundItem: { .approvedAndProgramPresent },
            rebootstrap: {}
        ).checkReadiness()

        #expect(readiness == .notReady(.daemonApprovedButNotRunning))

        let refusal = try #require(ReadinessResult(readiness: readiness, checkedAt: .now).refusal)
        #expect(refusal.cause == .daemonApprovedButNotRunning)
    }

    // MARK: - The automatic re-bootstrap (issue #93)

    let now = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// The status a healed daemon reports: a fresh pass, so a recovery can
    /// read as a recovery rather than as "inconclusive".
    private var passingStatus: DaemonStatus {
        DaemonStatus(
            observedAt: now,
            commitment: .idle,
            readiness: EnforcementReadinessReport(
                filterConfigurationIsEnabled: true,
                validation: .passed,
                validatedAt: now))
    }

    /// The whole gate, as a table: an attempt takes both the corroborated
    /// evidence *and* the unreachable answer. The answers that prove a daemon
    /// process exists — it took the request, or it answered and was not
    /// trusted — never warrant a bounce: a process that spoke could be
    /// enforcing, and Retreat does not bounce a component it cannot rule out.
    @Test("Only corroborated unreachability warrants an attempt")
    func onlyCorroboratedUnreachabilityWarrantsAnAttempt() {
        let unreachable = DaemonError.daemonUnavailable(detail: "connection invalidated")

        #expect(
            BackgroundItemStartupEvidence.approvedAndProgramPresent
                .warrantsRebootstrap(after: unreachable))
        #expect(
            !BackgroundItemStartupEvidence.narrowsNothing
                .warrantsRebootstrap(after: unreachable))

        #expect(
            !BackgroundItemStartupEvidence.approvedAndProgramPresent
                .warrantsRebootstrap(after: .daemonDidNotAnswer(afterSeconds: 5)))
        #expect(
            !BackgroundItemStartupEvidence.approvedAndProgramPresent
                .warrantsRebootstrap(after: .notAuthorized))
        #expect(
            !BackgroundItemStartupEvidence.approvedAndProgramPresent
                .warrantsRebootstrap(after: .internalFailure(detail: "unexpected")))
    }

    /// Issue #93's happy path: the attempt brings the daemon up, the re-run
    /// check passes, and the person never sees the failure state.
    @Test("A re-bootstrap that brings the daemon up passes without a word")
    func aSuccessfulRebootstrapPassesQuietly() async {
        let authority = StubCommitmentAuthorityClient(currentStatus: passingStatus)
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")

        let spy = RebootstrapSpy()
        spy.onAttempt = { authority.validationFailure = nil }

        let outcome = await DaemonEnforcementTest(
            authority: authority,
            now: { self.now },
            backgroundItem: { .approvedAndProgramPresent },
            rebootstrap: { @MainActor in spy.record() }
        ).runEnforcementTest()

        #expect(outcome == .passed)
        #expect(spy.attempts == 1)
        #expect(authority.validationRequests == 2)
    }

    @Test("A daemon that stays silent gets one attempt, not a loop")
    func oneAttemptThenTheNamedState() async {
        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")

        let spy = RebootstrapSpy()
        let outcome = await DaemonEnforcementTest(
            authority: authority,
            backgroundItem: { .approvedAndProgramPresent },
            rebootstrap: { @MainActor in spy.record() }
        ).runEnforcementTest()

        #expect(outcome == .didNotPass(.daemonApprovedButNotRunning))
        #expect(spy.attempts == 1)
        // One attempt, one more bounded check — the "asked again" the copy
        // claims, and nothing after it.
        #expect(authority.validationRequests == 2)
    }

    @Test("Uncorroborated silence attempts nothing")
    func uncorroboratedSilenceAttemptsNothing() async {
        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")

        let spy = RebootstrapSpy()
        let outcome = await DaemonEnforcementTest(
            authority: authority,
            backgroundItem: { .narrowsNothing },
            rebootstrap: { @MainActor in spy.record() }
        ).runEnforcementTest()

        #expect(outcome == .didNotPass(.daemonUnavailable))
        #expect(spy.attempts == 0)
        #expect(authority.validationRequests == 1)
    }

    @Test("A daemon that spoke is never bounced, whatever the evidence")
    func aDaemonThatSpokeIsNeverBounced() async {
        let authority = StubCommitmentAuthorityClient()
        let spy = RebootstrapSpy()

        for failure: DaemonError in [.daemonDidNotAnswer(afterSeconds: 5), .notAuthorized] {
            authority.validationFailure = failure
            _ = await DaemonEnforcementTest(
                authority: authority,
                backgroundItem: { .approvedAndProgramPresent },
                rebootstrap: { @MainActor in spy.record() }
            ).runEnforcementTest()
        }

        #expect(spy.attempts == 0)
    }

    /// The attempt itself can move the registration — an unregister that lands
    /// without its register, say — so the named state must follow the evidence
    /// as it stands after the attempt, not before it.
    @Test("The second silence is named from fresh evidence")
    func theSecondSilenceIsNamedFromFreshEvidence() async {
        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")

        let evidence = ScriptedEvidence([.approvedAndProgramPresent, .narrowsNothing])
        let outcome = await DaemonEnforcementTest(
            authority: authority,
            backgroundItem: { evidence.next() },
            rebootstrap: {}
        ).runEnforcementTest()

        #expect(outcome == .didNotPass(.daemonUnavailable))
    }

    /// The activation path keeps the same policy as onboarding's: recover
    /// quietly when the attempt lands, refuse with the named cause when it
    /// does not — one rule, both surfaces (ui-spec §2 principle 6).
    @Test("The readiness check recovers the same way, or refuses the same way")
    func theReadinessCheckRecoversOrRefusesTheSameWay() async {
        let healing = StubCommitmentAuthorityClient(currentStatus: passingStatus)
        healing.validationFailure = .daemonUnavailable(detail: "connection invalidated")
        let healingSpy = RebootstrapSpy()
        healingSpy.onAttempt = { healing.validationFailure = nil }

        let recovered = await DaemonEnforcementReadinessChecker(
            authority: healing,
            now: { self.now },
            backgroundItem: { .approvedAndProgramPresent },
            rebootstrap: { @MainActor in healingSpy.record() }
        ).checkReadiness()
        #expect(recovered == .ready)
        #expect(healingSpy.attempts == 1)

        let silent = StubCommitmentAuthorityClient()
        silent.validationFailure = .daemonUnavailable(detail: "connection invalidated")
        let silentSpy = RebootstrapSpy()

        let refused = await DaemonEnforcementReadinessChecker(
            authority: silent,
            backgroundItem: { .approvedAndProgramPresent },
            rebootstrap: { @MainActor in silentSpy.record() }
        ).checkReadiness()
        #expect(refused == .notReady(.daemonApprovedButNotRunning))
        #expect(silentSpy.attempts == 1)
        #expect(silent.validationRequests == 2)
    }

    // MARK: - The words

    /// The sentence that started this: "It may not be approved yet", said to
    /// three people whose background item was approved.
    @Test("No daemon obstacle guesses at a missing approval any more")
    func nothingGuessesAtAMissingApproval() {
        let daemonObstacles: [EnforcementTestObstacle] = [
            .daemonUnavailable, .daemonApprovedButNotRunning, .daemonNotAuthorized,
            .daemonDidNotAnswer,
        ]

        for obstacle in daemonObstacles {
            #expect(
                !OnboardingCopy.cause(obstacle).contains("may not be approved"),
                "“\(OnboardingCopy.cause(obstacle))” guesses at an approval Retreat did not check"
            )
        }
    }

    /// Issue #93 changed what System Settings is *for* in this state: the pane
    /// is named to be toggled, never to be approved. The approval is the one
    /// thing already established, and the old sentence's harm was sending
    /// people to check a switch that was on — the toggle is a different errand
    /// in the same pane, and the copy has to keep the two apart.
    @Test("System Settings is offered as a toggle, never as an approval")
    func systemSettingsIsAToggleNeverAnApproval() throws {
        let cause = OnboardingCopy.cause(.daemonApprovedButNotRunning)
        let refusal = ActivationRefusal(cause: .daemonApprovedButNotRunning).causeDetail
        let steps = OnboardingCopy.steps(for: .daemonApprovedButNotRunning)

        #expect(cause.contains("approved"))
        #expect(cause.contains("nothing here to approve"))

        // The lighter remedy leads, and it is the toggle — the move issue #93's
        // log timeline showed working.
        let toggle = try #require(steps.first)
        #expect(toggle.contains("Login Items & Extensions"))
        #expect(toggle.contains("off"))
        #expect(toggle.contains("back on"))
        #expect(refusal.contains("Login Items & Extensions"))

        // Nothing may read as "go grant the approval" — it is already granted.
        for line in [cause, refusal] + steps {
            #expect(!line.localizedCaseInsensitiveContains("approve it"))
            #expect(!line.contains("may not be approved"))
        }
    }

    /// Both surfaces say Retreat already tried the repair itself, because by
    /// the time either shows this state, it has (issue #93) — and "tried",
    /// not "did": the attempt can be refused by SMAppService, and the retry
    /// runs either way.
    @Test("Both surfaces say the automatic attempt already happened")
    func bothSurfacesSayTheAttemptHappened() {
        #expect(
            OnboardingCopy.cause(.daemonApprovedButNotRunning)
                .contains("tried re-registering"))
        #expect(
            ActivationRefusal(cause: .daemonApprovedButNotRunning).causeDetail
                .contains("tried re-registering"))
    }

    /// Retreat cannot read launchd's record of the background item, so the
    /// reason stays a likelihood in both places it is offered (ui-spec §2).
    @Test("The likely cause is offered as likely, never as a finding")
    func theCauseIsHedged() {
        let cause = OnboardingCopy.cause(.daemonApprovedButNotRunning)
        let refusal = ActivationRefusal(cause: .daemonApprovedButNotRunning).causeDetail

        #expect(cause.contains("Usually"))
        #expect(cause.contains("can’t read that record to be certain"))
        #expect(refusal.contains("Usually"))
    }

    /// The recovery goes lightest first: the toggle issue #93 proved out, then
    /// the whole cycle — because nothing shorter was observed to clear a stale
    /// record, and the restart is the step that cannot be dropped.
    @Test("The fix leads with the toggle and keeps the full cycle, in order")
    func theFixLeadsWithTheToggleAndKeepsTheWholeCycle() throws {
        let steps = OnboardingCopy.steps(for: .daemonApprovedButNotRunning)
        #expect(steps.count == 5)

        let toggle = try #require(steps.first)
        #expect(toggle.contains("switch Retreat off"))
        // The toggle re-raises the consent alert (issue #93's observed
        // sequence), so the step says what to answer.
        #expect(toggle.contains("Allow"))
        #expect(toggle.contains("run this test again"))

        let uninstall = try #require(steps.first { $0.contains("Uninstall Retreat…") })
        #expect(uninstall.contains("If nothing changes"))

        let trash = try #require(steps.first { $0.contains("Trash") })
        #expect(trash.contains("empty the Trash"))

        let restart = try #require(steps.first { $0.contains("Restart this Mac") })
        #expect(restart.contains("old record"))

        let reinstall = try #require(steps.last)
        #expect(reinstall.contains("Install Retreat again"))

        // Order matters: the toggle before anything destructive, and the
        // restart after the deletion and before the reinstall, or the record
        // survives (docs/distribution.md).
        let toggleIndex = try #require(steps.firstIndex(of: toggle))
        let uninstallIndex = try #require(steps.firstIndex(of: uninstall))
        let restartIndex = try #require(steps.firstIndex(of: restart))
        let trashIndex = try #require(steps.firstIndex(of: trash))
        #expect(toggleIndex < uninstallIndex)
        #expect(uninstallIndex < trashIndex)
        #expect(trashIndex < restartIndex)
        #expect(restartIndex < steps.count - 1)
    }

    /// A numbered fix is offered for the one obstacle that has one. A heading
    /// over an empty list would promise a fix Retreat does not have.
    @Test("Only the obstacle with a sequence for a fix carries steps")
    func onlyOneObstacleCarriesSteps() {
        for obstacle in EnforcementTestObstacle.allCases
        where obstacle != .daemonApprovedButNotRunning {
            #expect(
                OnboardingCopy.steps(for: obstacle).isEmpty,
                "\(obstacle) offers numbered steps that nothing wrote"
            )
        }
    }

    /// The two surfaces that offer a numbered fix introduce it identically.
    @Test("Both numbered fixes share one heading")
    func oneHeadingForBothFixes() {
        let recovery = PrivilegedComponentRecovery(
            component: .backgroundItem,
            obstacle: .registrationNotFound
        )
        #expect(recovery.stepsHeading == OnboardingCopy.fixStepsHeading)
    }

    /// Every daemon obstacle still reads as itself. Four states, four sentences.
    @Test("The four daemon states are four different sentences")
    func eachDaemonStateReadsAsItself() {
        let sentences = [
            OnboardingCopy.cause(.daemonUnavailable),
            OnboardingCopy.cause(.daemonApprovedButNotRunning),
            OnboardingCopy.cause(.daemonNotAuthorized),
            OnboardingCopy.cause(.daemonDidNotAnswer),
        ]
        #expect(Set(sentences).count == sentences.count)

        let causes = ActivationRefusalCause.allSampleCauses.map {
            ActivationRefusal(cause: $0).causeDetail
        }
        #expect(Set(causes).count == causes.count)
    }
}

/// Counts re-bootstrap attempts, so the tests can hold the policy to its
/// "once per observation" word — and optionally heals the stub daemon, the way
/// a real re-bootstrap brings the real one up.
@MainActor
private final class RebootstrapSpy {
    private(set) var attempts = 0
    var onAttempt: () -> Void = {}

    func record() {
        attempts += 1
        onAttempt()
    }
}

/// A scripted sequence of evidence readings, for the paths that read twice.
/// Locked rather than actor-hopped because the seam it feeds is synchronous.
private final class ScriptedEvidence: @unchecked Sendable {
    private let lock = NSLock()
    private var readings: [BackgroundItemStartupEvidence]

    init(_ readings: [BackgroundItemStartupEvidence]) {
        self.readings = readings
    }

    func next() -> BackgroundItemStartupEvidence {
        lock.lock()
        defer { lock.unlock() }
        return readings.isEmpty ? .narrowsNothing : readings.removeFirst()
    }
}
