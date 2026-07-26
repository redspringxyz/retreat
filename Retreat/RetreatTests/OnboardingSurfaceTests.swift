import Foundation
import RetreatCore
import RetreatIPC
import SystemExtensions
import Testing

@testable import Retreat

/// What onboarding *says*, and what it maps from what macOS and the daemon
/// report (ticket 0012).
///
/// The mappings are where an honest surface is won or lost: every row, panel
/// and named cause here is derived from something observed, and this suite is
/// what stops a new case from quietly acquiring copy that claims more than the
/// evidence supports.
@MainActor
struct OnboardingSurfaceTests {
    // MARK: - The system extension, as a checklist row

    @Test("Ticket 0005's activation states map onto the checklist without inventing an approval")
    func systemExtensionStatesMapOntoRows() {
        #expect(PrivilegedComponentApproval(systemExtension: .notRequested) == .notRequested)
        #expect(PrivilegedComponentApproval(systemExtension: .requesting) == .waiting)
        #expect(PrivilegedComponentApproval(systemExtension: .awaitingApproval) == .waiting)
        #expect(PrivilegedComponentApproval(systemExtension: .installed) == .approved)
        #expect(
            PrivilegedComponentApproval(systemExtension: .blocked(.approvalRefused))
                == .needsRecovery(.notAllowed))
        #expect(
            PrivilegedComponentApproval(systemExtension: .blocked(.appNotInApplications))
                == .needsRecovery(.appNotInApplications))
        #expect(
            PrivilegedComponentApproval(systemExtension: .blocked(.other(code: 7)))
                == .needsRecovery(.unattributed(code: 7)))
    }

    /// An extension that installs after a restart is not an approval: until the
    /// restart there is nothing on the network path, and a row that read
    /// "Approved" would send someone into a test that cannot pass with no idea
    /// why.
    @Test("An extension that lands after a restart says so rather than reading as approved")
    func installsAfterRestartIsNotAnApproval() {
        let approval = PrivilegedComponentApproval(systemExtension: .installsAfterRestart)

        #expect(approval == .needsRecovery(.restartRequired))
        #expect(!approval.isApproved)
    }

    /// A superseded request happens whenever activation is asked for twice,
    /// which onboarding does by design. It is not something to put in front of
    /// a person.
    @Test("A superseded request keeps the row watching rather than raising a panel")
    func supersededKeepsWatching() {
        #expect(PrivilegedComponentApproval(systemExtension: .blocked(.superseded)) == .waiting)
    }

    @Test("Ticket 0003's registration states map onto the checklist")
    func backgroundItemStatesMapOntoRows() {
        #expect(PrivilegedComponentApproval(backgroundItem: .enabled) == .approved)
        #expect(PrivilegedComponentApproval(backgroundItem: .awaitingApproval) == .waiting)
        #expect(PrivilegedComponentApproval(backgroundItem: .notRegistered) == .notRequested)
        #expect(
            PrivilegedComponentApproval(backgroundItem: .notFound)
                == .needsRecovery(.appNotInApplications))
    }

    // MARK: - Rows

    @Test("Every row says what it is and where its approval stands")
    func everyRowSaysSomething() {
        for component in PrivilegedComponent.allCases {
            for approval in PrivilegedComponentApproval.allSampleApprovals {
                let row = PrivilegedComponentRow(component: component, approval: approval)

                #expect(!row.label.isEmpty)
                #expect(!row.detail.isEmpty)
                #expect(row.accessibilityLabel.contains(row.label))
                #expect(row.isApproved == approval.isApproved)
            }
        }
    }

    /// The badge is the visible sign that Retreat is watching rather than
    /// waiting to be told. It belongs to exactly one state.
    @Test("Only a waiting row watches")
    func onlyWaitingRowsWatch() {
        for component in PrivilegedComponent.allCases {
            for approval in PrivilegedComponentApproval.allSampleApprovals {
                let row = PrivilegedComponentRow(component: component, approval: approval)
                #expect(row.isWatching == (approval == .waiting))
                #expect((row.watchingBadge != nil) == (approval == .waiting))
            }
        }
    }

    // MARK: - Recovery panels

    @Test("Every obstacle names a cause and a numbered fix")
    func everyObstacleNamesACauseAndAFix() {
        for component in PrivilegedComponent.allCases {
            for obstacle in PrivilegedComponentObstacle.allSampleObstacles {
                let recovery = PrivilegedComponentRecovery(
                    component: component,
                    obstacle: obstacle
                )

                #expect(!recovery.heading.isEmpty)
                #expect(!recovery.body.isEmpty)
                #expect(recovery.steps.count >= 2)
                #expect(recovery.steps.allSatisfy { !$0.isEmpty })
                // A pane is named only where one can help, and where it is
                // named the button says which pane it is.
                #expect((recovery.destination != nil) == (recovery.openTitle != nil))
            }
        }
    }

    /// An unattributed obstacle keeps its code rather than being flattened into
    /// a mystery — the person reporting it has something to report.
    @Test("An unattributed obstacle carries its code into the copy")
    func unattributedObstaclesCarryTheirCode() {
        let recovery = PrivilegedComponentRecovery(
            component: .systemExtension,
            obstacle: .unattributed(code: 4099)
        )

        #expect(recovery.body.contains("4099"))
    }

    // MARK: - The end-to-end test's verdict

    @Test("Ticket 0007's verdicts map one to one, with nothing collapsed")
    func validationFailuresMapOneToOne() {
        let expected: [EnforcementValidationFailure: EnforcementTestObstacle] = [
            .extensionNotApproved: .extensionNotApproved,
            .filterNotArmed: .filterNotArmed,
            .connectionNotDropped: .connectionNotDropped,
            .networkUnavailable: .networkUnavailable,
            .inconclusive: .inconclusive,
        ]

        for failure in EnforcementValidationFailure.allCases {
            #expect(EnforcementTestObstacle(failure) == expected[failure])
        }
    }

    @Test("A passing, fresh report is the only thing read as a pass")
    func onlyAFreshPassPasses() {
        let now = Date()
        let passed = EnforcementReadinessReport(
            filterIsArmed: true,
            validation: .passed,
            validatedAt: now
        )

        #expect(DaemonEnforcementTest.outcome(for: passed, asOf: now) == .passed)
    }

    /// A check that just ran and came back never-validated or already stale did
    /// not produce a verdict. That is not a pass and not a named failure
    /// either — Retreat says it could not attribute the result.
    @Test("A report with no usable verdict is inconclusive, never a pass")
    func aReportWithoutAVerdictIsInconclusive() {
        let now = Date()

        #expect(
            DaemonEnforcementTest.outcome(for: EnforcementReadinessReport(), asOf: now)
                == .didNotPass(.inconclusive))

        let stale = EnforcementReadinessReport(
            filterIsArmed: true,
            validation: .passed,
            validatedAt: now.addingTimeInterval(-600)
        )
        #expect(DaemonEnforcementTest.outcome(for: stale, asOf: now) == .didNotPass(.inconclusive))
    }

    @Test("A named failure survives being stale rather than becoming a procedural one")
    func aNamedFailureSurvivesStaleness() {
        let now = Date()
        let report = EnforcementReadinessReport(
            filterIsArmed: true,
            validation: .failed(.connectionNotDropped),
            validatedAt: now.addingTimeInterval(-600)
        )

        #expect(
            DaemonEnforcementTest.outcome(for: report, asOf: now)
                == .didNotPass(.connectionNotDropped))
    }

    @Test("Unreachable and unverifiable are different things to say")
    func unreachableAndUnverifiableAreDistinct() {
        #expect(
            DaemonEnforcementTest.obstacle(for: .daemonUnavailable(detail: "not installed"))
                == .daemonUnavailable)
        #expect(DaemonEnforcementTest.obstacle(for: .notAuthorized) == .daemonNotAuthorized)
        #expect(
            DaemonEnforcementTest.obstacle(for: .internalFailure(detail: "?")) == .inconclusive)
    }

    /// ADR 0017, as amended on 2026-07-25: the pre-activation check is carved
    /// out of the offline guarantee, so an offline Mac is *refused* — and the
    /// refusal has to be nameable rather than folded into "couldn't confirm".
    @Test("An offline Mac is named as offline, not blamed on Retreat")
    func offlineIsItsOwnNamedCause() {
        let now = Date()
        let offline = EnforcementReadinessReport(
            filterIsArmed: true,
            validation: .failed(.networkUnavailable),
            validatedAt: now
        )

        #expect(
            DaemonEnforcementTest.outcome(for: offline, asOf: now)
                == .didNotPass(.networkUnavailable))

        let cause = OnboardingCopy.cause(.networkUnavailable)
        #expect(cause.contains("offline"))
        #expect(cause != OnboardingCopy.cause(.inconclusive))
        #expect(cause != OnboardingCopy.cause(.connectionNotDropped))

        // And the step says why a Commitment needs the network at all, rather
        // than leaving someone to discover it at the moment of activation.
        #expect(OnboardingCopy.testNeedsNetwork.contains("Commitment"))
        #expect(OnboardingCopy.doneChecksBeforeEveryCommitment.contains("Commitment"))
    }

    @Test("Every cause is a distinct sentence — no two obstacles share copy")
    func everyCauseIsDistinct() {
        let causes = EnforcementTestObstacle.allCases.map(OnboardingCopy.cause)

        #expect(Set(causes).count == causes.count)
        #expect(causes.allSatisfy { !$0.isEmpty })
    }

    // MARK: - The deep links

    @Test("Every destination is a well-formed System Settings link")
    func everyDestinationIsAWellFormedLink() {
        for destination in SystemSettingsDestination.allCases {
            #expect(destination.url.scheme == "x-apple.systempreferences")
            #expect(!(destination.url.absoluteString.hasSuffix(":")))
        }

        #expect(Set(SystemSettingsDestination.allCases.map(\.url)).count
            == SystemSettingsDestination.allCases.count)
    }

    // MARK: - The words

    /// The whole surface, swept for a way out. Onboarding is the one place a
    /// "skip" would be tempting, and ADR 0014 is unambiguous that there is not
    /// one — so no sentence anywhere in it may offer, hint at, or apologise for
    /// one.
    @Test("Nothing in onboarding offers a way past the check")
    func nothingOffersAWayPast() {
        let escapes = [
            #"\bskip\b"#, #"\bskipped\b"#, #"\blater\b"#, #"\bcontinue anyway\b"#,
            #"\bproceed anyway\b"#, #"\bignore\b"#, #"\bdismiss\b"#, #"\bbypass\b"#,
        ]

        for line in OnboardingCorpus.everyLine {
            for escape in escapes {
                #expect(
                    line.range(of: escape, options: [.regularExpression, .caseInsensitive]) == nil,
                    "“\(line)” hints at a way past the end-to-end test (\(escape))"
                )
            }
        }
    }

    /// The Degraded register applies to onboarding's failure states too: they
    /// are honest, not alarming, and nothing here has "gone wrong".
    @Test("No failure state reaches for the alarming register")
    func noFailureStateIsAlarming() {
        let alarming = [
            #"\bfailed\b"#, #"\bfailure\b"#, #"\berror\b"#, #"\bbroken\b"#, #"\bdisabled\b"#,
            #"\bturned off\b"#, #"\bfatal\b"#,
        ]

        for line in OnboardingCorpus.everyLine {
            for word in alarming {
                #expect(
                    line.range(of: word, options: [.regularExpression, .caseInsensitive]) == nil,
                    "“\(line)” uses the alarming register (\(word))"
                )
            }
        }
    }

    @Test("The window title carries the step counter, and only four steps exist")
    func theTitleCarriesTheStep() {
        #expect(OnboardingCopy.windowTitle(step: .welcome) == "Set up Retreat — 1 of 4")
        #expect(OnboardingCopy.windowTitle(step: .done) == "Set up Retreat — 4 of 4")
        #expect(OnboardingStep.count == 4)
        #expect(OnboardingStep.allCases.map(\.number) == [1, 2, 3, 4])
    }

    /// The welcome has to say the three things ui-spec §6.1 asks for, including
    /// the boundary story 63 exists for. A welcome that skipped it would be the
    /// product claiming more than ADR 0001 allows.
    @Test("The welcome states the resistance boundary in plain language")
    func theWelcomeStatesTheBoundary() {
        let boundary = OnboardingCopy.boundaryBody

        #expect(boundary.contains("erasing macOS"))
        #expect(boundary.contains("Recovery Mode"))
        #expect(boundary.contains("device-management"))
        #expect(OnboardingCopy.oneWayBody.contains("stopped early"))
        #expect(OnboardingCopy.commitmentBody.contains("End Time"))
    }
}

/// Every line onboarding can say, gathered once and read by both the sweeps
/// here and the canonical-language sweep.
@MainActor
enum OnboardingCorpus {
    static var everyLine: [String] {
        var lines = OnboardingCopy.everyLine

        for component in PrivilegedComponent.allCases {
            for approval in PrivilegedComponentApproval.allSampleApprovals {
                lines.append(
                    contentsOf: PrivilegedComponentRow(component: component, approval: approval)
                        .everyLine
                )
            }
            for obstacle in PrivilegedComponentObstacle.allSampleObstacles {
                lines.append(
                    contentsOf: PrivilegedComponentRecovery(
                        component: component,
                        obstacle: obstacle
                    ).everyLine
                )
            }
        }

        return lines
    }
}
