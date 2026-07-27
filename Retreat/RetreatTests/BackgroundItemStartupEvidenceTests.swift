import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Issue #79: a background item whose registration macOS reports as `enabled`,
/// whose program is on disk in this bundle, and which still does not answer.
///
/// Three observations on 2026-07-26/27, and each time Retreat said the item
/// "may not be approved yet" — sending someone to a switch that was already on.
/// These tests pin both halves of the fix: the evidence that tells the two
/// situations apart, and the limit on what that evidence is allowed to claim.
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
            backgroundItem: { .approvedAndProgramPresent }
        ).runEnforcementTest()
        #expect(corroborated == .didNotPass(.daemonApprovedButNotRunning))
        #expect(corroborated.state.didPass == false)

        let bare = await DaemonEnforcementTest(
            authority: authority,
            backgroundItem: { .narrowsNothing }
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
            backgroundItem: { .approvedAndProgramPresent }
        ).checkReadiness()

        #expect(readiness == .notReady(.daemonApprovedButNotRunning))

        let refusal = try #require(ReadinessResult(readiness: readiness, checkedAt: .now).refusal)
        #expect(refusal.cause == .daemonApprovedButNotRunning)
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

    /// Nothing in System Settings is wrong in this state, so nothing may send
    /// anyone there — the specific harm the old sentence did.
    @Test("The named state sends nobody to System Settings")
    func theNamedStateSendsNobodyToSystemSettings() {
        let cause = OnboardingCopy.cause(.daemonApprovedButNotRunning)
        let refusal = ActivationRefusal(cause: .daemonApprovedButNotRunning).causeDetail

        #expect(cause.contains("approved"))
        #expect(cause.contains("nothing here to approve"))
        #expect(!cause.contains("Login Items"))
        #expect(refusal.contains("Nothing in System Settings needs changing"))

        for line in OnboardingCopy.steps(for: .daemonApprovedButNotRunning) {
            #expect(!line.contains("System Settings"), "“\(line)” routes through the wrong pane")
        }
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

    /// The recovery is the whole cycle, because nothing shorter was observed to
    /// clear it — and the restart is the step that cannot be dropped.
    @Test("The fix is the full cycle, in order")
    func theFixIsTheWholeCycle() throws {
        let steps = OnboardingCopy.steps(for: .daemonApprovedButNotRunning)
        #expect(steps.count == 4)

        let uninstall = try #require(steps.first)
        #expect(uninstall.contains("Uninstall Retreat…"))

        let trash = try #require(steps.first { $0.contains("Trash") })
        #expect(trash.contains("empty the Trash"))

        let restart = try #require(steps.first { $0.contains("Restart this Mac") })
        #expect(restart.contains("old record"))

        let reinstall = try #require(steps.last)
        #expect(reinstall.contains("Install Retreat again"))

        // Order matters: the restart has to come after the deletion and before
        // the reinstall, or the record survives (docs/distribution.md).
        let restartIndex = try #require(steps.firstIndex(of: restart))
        let trashIndex = try #require(steps.firstIndex(of: trash))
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
