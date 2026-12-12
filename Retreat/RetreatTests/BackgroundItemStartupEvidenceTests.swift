import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// Registration evidence narrows a diagnosis. It never proves that stopping
/// a service is safe.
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

    @Test("Each retry asks once and leaves an unreachable service registered")
    func recoveryIsNonDisruptive() async {
        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonUnavailable(detail: "connection invalidated")
        let checker = DaemonEnforcementReadinessChecker(
            authority: authority, backgroundItem: { .approvedAndProgramPresent }
        )
        #expect(await checker.runEnforcementTest() == .didNotPass(.daemonApprovedButNotRunning))
        #expect(authority.validationRequests == 1)
        #expect(await checker.checkReadiness() == .notReady(.daemonApprovedButNotRunning))
        #expect(authority.validationRequests == 2)
        let cause = OnboardingCopy.cause(.daemonApprovedButNotRunning)
        #expect(cause == ActivationRefusal(cause: .daemonApprovedButNotRunning).causeDetail)
        #expect(cause.contains("approved"))
        let instructions = ([cause] + OnboardingCopy.steps(for: .daemonApprovedButNotRunning))
            .joined(separator: " ")
        for unsafe in ["switch Retreat off", "Uninstall", "Trash", "re-register"] {
            #expect(!instructions.contains(unsafe))
        }
    }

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
