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
    /// Both bundle locations, injected. Nothing here asks where the test runner
    /// lives: the rules under test are about not mistaking one bundle's location
    /// for another's failure (issue #55).
    let inApplications = URL(fileURLWithPath: "/Applications/Retreat.app")
    let inDownloads = URL(fileURLWithPath: "/Users/someone/Downloads/Retreat.app")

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
            PrivilegedComponentApproval(systemExtension: .blocked(.extensionNotFound(code: 4)))
                == .needsRecovery(.extensionNotFound(code: 4)))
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
        for bundle in [inApplications, inDownloads] {
            #expect(PrivilegedComponentApproval(backgroundItem: .enabled, bundleAt: bundle)
                == .approved)
            #expect(PrivilegedComponentApproval(backgroundItem: .awaitingApproval, bundleAt: bundle)
                == .waiting)
            #expect(PrivilegedComponentApproval(backgroundItem: .notRegistered, bundleAt: bundle)
                == .notRequested)
        }
    }

    /// The second false diagnosis. `SMAppService` reports `notFound` both for an
    /// app in the wrong folder and for a Mac with no usable record of the daemon,
    /// and Retreat told both of them to move the app — including the one already
    /// in `/Applications` (issue #55).
    @Test("A background item macOS cannot find says which of the two things it is")
    func aNotFoundBackgroundItemIsCrossCheckedAgainstTheAppsLocation() {
        #expect(
            PrivilegedComponentApproval(backgroundItem: .notFound, bundleAt: inDownloads)
                == .needsRecovery(.appNotInApplications))
        #expect(
            PrivilegedComponentApproval(backgroundItem: .notFound, bundleAt: inApplications)
                == .needsRecovery(.registrationNotFound))
    }

    // MARK: - Asking macOS to register

    /// `.notFound` used to be the one state Retreat would never ask from — and
    /// registration is the only call that could create the record it is missing,
    /// or return a real reason it cannot (issue #55).
    @Test("Registration is attempted from notFound as well as from notRegistered")
    func registrationIsAttemptedFromNotFound() throws {
        for state in [DaemonRegistration.State.notRegistered, .notFound] {
            let attempts = RegistrationAttempts()
            let source = BackgroundItemApprovalSource(
                bundleURL: inApplications,
                readState: { state },
                register: attempts.succeed
            )

            source.requestApproval()

            #expect(attempts.count == 1, "no registration attempted from \(state)")
        }
    }

    @Test("Nothing is asked of macOS when the daemon is already registered")
    func registrationIsNotRepeatedOnceRegistered() {
        for state in [DaemonRegistration.State.enabled, .awaitingApproval] {
            let attempts = RegistrationAttempts()
            let source = BackgroundItemApprovalSource(
                bundleURL: inApplications,
                readState: { state },
                register: attempts.succeed
            )

            source.requestApproval()

            #expect(attempts.count == 0, "registration attempted from \(state)")
        }
    }

    /// The acceptance criterion in one test: a refused registration is reported
    /// as what it was, with the code macOS gave, and never as the instruction to
    /// move an app that is already where it belongs.
    @Test("A registration macOS refused surfaces as its own recovery, not as a move-the-app panel")
    func aRefusedRegistrationIsItsOwnRecovery() throws {
        let attempts = RegistrationAttempts()
        let source = BackgroundItemApprovalSource(
            bundleURL: inApplications,
            readState: { .notFound },
            register: { try attempts.fail(code: 4099) }
        )

        source.requestApproval()

        #expect(attempts.count == 1)
        #expect(source.approval == .needsRecovery(.unattributed(code: 4099)))
        #expect(try #require(source.approval.obstacle) != .appNotInApplications)
    }

    /// A location fact outranks a guess: an app genuinely outside `/Applications`
    /// keeps that answer even after a registration that could not work fails.
    @Test("A refusal does not overwrite the one thing Retreat can attribute")
    func aRefusalDoesNotOverwriteTheLocationFact() {
        let attempts = RegistrationAttempts()
        let source = BackgroundItemApprovalSource(
            bundleURL: inDownloads,
            readState: { .notFound },
            register: { try attempts.fail(code: 1) }
        )

        source.requestApproval()

        #expect(source.approval == .needsRecovery(.appNotInApplications))
    }

    /// Registration attempts, counted, with either answer macOS can give.
    @MainActor
    final class RegistrationAttempts {
        private(set) var count = 0

        func succeed() {
            count += 1
        }

        func fail(code: Int) throws {
            count += 1
            throw NSError(domain: "SMAppServiceErrorDomain", code: code)
        }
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

    /// The rows are named by what they do — the macOS jargon appears only
    /// inside System Settings, where macOS owns it (ux-overhaul wireframes).
    @Test("The rows say what the components do, not what macOS calls them")
    func rowsAreNamedByWhatTheyDo() {
        let blocking = PrivilegedComponentRow(component: .systemExtension, approval: .waiting)
        let protection = PrivilegedComponentRow(component: .backgroundItem, approval: .waiting)

        #expect(blocking.label == "Website blocking")
        #expect(protection.label == "Background protection")

        for row in [blocking, protection] {
            #expect(!row.label.localizedCaseInsensitiveContains("extension"))
            #expect(!row.label.localizedCaseInsensitiveContains("item"))
        }
    }

    // MARK: - The filter-content consent row

    @Test("Every consent state says what it is and where it stands")
    func everyConsentStateSaysSomething() {
        for state in FilterConsentState.allSampleStates {
            let row = FilterConsentRow(state: state)

            #expect(row.label == "Network filtering")
            #expect(!row.detail.isEmpty)
            #expect(row.accessibilityLabel.contains(row.label))
            #expect(row.accessibilityLabel.contains(row.detail))
        }
    }

    /// The row's whole job is to be matched to macOS's alert, so the waiting
    /// state names the button the alert offers — and the states draw with the
    /// same marks the component rows use, so the checklist reads as one list.
    @Test("The waiting consent names the Allow button, and the marks are the shared ones")
    func theConsentRowSpeaksTheAlertsLanguage() {
        #expect(FilterConsentRow(state: .waiting).detail.contains("Allow"))
        #expect(OnboardingCopy.consentHelp.contains("Don’t Allow"))

        #expect(FilterConsentRow(state: .notYetAsked).mark == .notRequested)
        #expect(FilterConsentRow(state: .waiting).mark == .waiting)
        #expect(FilterConsentRow(state: .granted).mark == .approved)
    }

    /// Three things are asked for now, and the copy counts them the same way
    /// everywhere a count appears.
    @Test("The subtitle and the welcome agree on how many approvals setup takes")
    func theApprovalCountsAgree() {
        #expect(OnboardingCopy.approvalsSubtitle.contains("three"))
        #expect(OnboardingCopy.welcomeFooter.contains("three"))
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

    /// The same rule for the obstacle issue #55 added: macOS said a number, and
    /// the panel says that number rather than a story about folders.
    @Test("A not-found extension names the code macOS reported")
    func aNotFoundExtensionNamesItsCode() {
        let recovery = PrivilegedComponentRecovery(
            component: .systemExtension,
            obstacle: .extensionNotFound(code: 4)
        )

        #expect(recovery.body.contains("4"))
        #expect(recovery.destination == .loginItemsAndExtensions)
    }

    /// Only the two obstacles a person fixes outside System Settings may leave
    /// the panel — and the step's footer — without a pane. Everything else has
    /// one, because being sent nowhere is only better than being sent to the
    /// wrong place.
    @Test("Exactly the obstacles System Settings cannot fix have no pane")
    func onlyObstaclesOutsideSystemSettingsHaveNoPane() {
        for component in PrivilegedComponent.allCases {
            for obstacle in PrivilegedComponentObstacle.allSampleObstacles {
                let recovery = PrivilegedComponentRecovery(
                    component: component,
                    obstacle: obstacle
                )
                let fixedElsewhere =
                    obstacle == .appNotInApplications || obstacle == .restartRequired

                #expect((recovery.destination == nil) == fixedElsewhere)
            }
        }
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
            filterConfigurationIsEnabled: true,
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
            filterConfigurationIsEnabled: true,
            validation: .passed,
            validatedAt: now.addingTimeInterval(-600)
        )
        #expect(DaemonEnforcementTest.outcome(for: stale, asOf: now) == .didNotPass(.inconclusive))
    }

    @Test("A named failure survives being stale rather than becoming a procedural one")
    func aNamedFailureSurvivesStaleness() {
        let now = Date()
        let report = EnforcementReadinessReport(
            filterConfigurationIsEnabled: true,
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

    /// Issue #76: the step used to spin here forever, because the call behind it
    /// never returned. Bounded now — and a bound that expired is a did-not-pass
    /// naming the background item, never a pass and never a spinner that
    /// outlives the wait.
    @Test("A daemon that never answers is a did-not-pass that names it")
    func aDaemonThatNeverAnswersIsANamedDidNotPass() async {
        #expect(
            DaemonEnforcementTest.obstacle(for: .daemonDidNotAnswer(afterSeconds: 5))
                == .daemonDidNotAnswer)

        let authority = StubCommitmentAuthorityClient()
        authority.validationFailure = .daemonDidNotAnswer(afterSeconds: 5)

        let outcome = await DaemonEnforcementTest(authority: authority).runEnforcementTest()

        #expect(outcome == .didNotPass(.daemonDidNotAnswer))
        #expect(outcome.state.didPass == false)
        #expect(outcome.state.isRunning == false)
        // Silence points at nothing a person can approve, so the quieter route
        // back to the approvals is not offered beside the retry.
        #expect(EnforcementTestObstacle.daemonDidNotAnswer.pointsAtAnApproval == false)
    }

    /// Three different things, three different sentences: nothing there,
    /// something there that Retreat will not trust, and something there that
    /// said nothing.
    @Test("The copy for silence is not the copy for unreachable or untrusted")
    func silenceReadsAsItself() {
        let silence = OnboardingCopy.cause(.daemonDidNotAnswer)

        #expect(silence != OnboardingCopy.cause(.daemonUnavailable))
        #expect(silence != OnboardingCopy.cause(.daemonNotAuthorized))
        #expect(silence.contains("never answered"))
    }

    /// ADR 0017, as amended on 2026-07-25: the pre-activation check is carved
    /// out of the offline guarantee, so an offline Mac is *refused* — and the
    /// refusal has to be nameable rather than folded into "couldn't confirm".
    @Test("An offline Mac is named as offline, not blamed on Retreat")
    func offlineIsItsOwnNamedCause() {
        let now = Date()
        let offline = EnforcementReadinessReport(
            filterConfigurationIsEnabled: true,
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

    /// macOS 15 is the product's floor, and on Sequoia both approvals live in one
    /// pane: system extensions left Privacy & Security for General ▸ Login Items
    /// & Extensions (Apple, HT120363). Retreat sent people to the macOS 14 pane,
    /// where there is nothing about Retreat to find, and the walkthrough in issue
    /// #55 was spent scrolling it.
    ///
    /// This pins the identifier as well as the words, because the identifier is
    /// the half no manual step can be relied on to notice: an identifier macOS
    /// no longer knows opens System Settings at whatever pane it was last on.
    @Test("One pane, the macOS 15 one, in the link and in every sentence")
    func theOnlyPaneIsTheMacOS15One() {
        #expect(SystemSettingsDestination.allCases == [.loginItemsAndExtensions])
        #expect(
            SystemSettingsDestination.loginItemsAndExtensions.url.absoluteString
                == "x-apple.systempreferences:com.apple.LoginItems-Settings.extension")

        for line in OnboardingCorpus.everyLine {
            #expect(
                !line.contains("Privacy & Security"),
                "“\(line)” names the pane macOS 14 kept the approval in"
            )
        }
    }

    /// A pane named in the copy and a pane the button opens have to be the same
    /// pane. They drifted apart once already — the row said Privacy & Security
    /// while the fix had moved — and nothing noticed.
    @Test("A recovery that offers a pane names that pane in its steps")
    func theStepsNameThePaneTheButtonOpens() throws {
        for component in PrivilegedComponent.allCases {
            for obstacle in PrivilegedComponentObstacle.allSampleObstacles {
                let recovery = PrivilegedComponentRecovery(
                    component: component,
                    obstacle: obstacle
                )
                guard recovery.destination == .loginItemsAndExtensions else { continue }

                #expect(try #require(recovery.openTitle).contains("Login Items & Extensions"))
                #expect(recovery.steps.contains { $0.contains("Login Items & Extensions") })
            }
        }
    }

    /// The pane's contents are state-dependent, and one recovery panel used to
    /// forget it: Login Items & Extensions lists a Network Extensions section
    /// only once macOS has a network extension registered. `extensionNotFound` is
    /// precisely the state in which none is, so "press the ⓘ next to Network
    /// Extensions" was an instruction with nothing to press it on (issue #58).
    @Test("The not-found extension's fix leads with the restart, not a row that may be absent")
    func theNotFoundExtensionDoesNotAssumeTheNetworkExtensionsRowExists() throws {
        let recovery = PrivilegedComponentRecovery(
            component: .systemExtension,
            obstacle: .extensionNotFound(code: 4)
        )

        // The restart is the remedy, so it is step 1 rather than a postscript.
        let first = try #require(recovery.steps.first)
        #expect(first.contains("Restart"))
        #expect(first.contains("Try again"))

        // The pane is still named, because a leftover from an earlier install is
        // the one thing worth looking for there — and is the only reason the
        // section would be listed at all. The step says both of those things.
        let pane = try #require(recovery.steps.first { $0.contains("Network Extensions") })
        #expect(pane != first)
        #expect(pane.contains("only once"))
        #expect(pane.contains("earlier install"))

        // The contrast is deliberate: macOS refusing an approval it *asked* about
        // means the extension is registered, so that panel's row is really there.
        let refused = PrivilegedComponentRecovery(
            component: .systemExtension,
            obstacle: .notAllowed
        )
        #expect(refused.steps.contains { $0.contains("ⓘ next to Network Extensions") })
    }

    /// The approval help names the pane *and* both rows inside it, because
    /// "Login Items & Extensions" is a long pane to arrive at not knowing what
    /// to look for — and it names them in the running macOS's own words.
    @Test("The approval help says where in System Settings the approvals are")
    func theApprovalHelpNamesThePlaceWithinThePane() {
        for major in SystemSettingsVocabulary.sampleMajorVersions {
            let help = OnboardingCopy.approvalHelpWaiting(onMacOS: major)

            #expect(help.contains("Login Items & Extensions"))
            #expect(help.contains("Network Extensions"))
            #expect(help.contains(SystemSettingsVocabulary.backgroundSection(onMacOS: major)))
        }
    }

    /// macOS 26 renamed the per-app background section, and copy that kept the
    /// macOS 15 words would send someone hunting for a heading that is not on
    /// their screen — the drift that once pointed people at Privacy & Security
    /// (issue #55), one rename later. The rename is pinned as a floor: macOS 27
    /// keeps Tahoe's words until someone verifies otherwise.
    @Test("The background section is named in the running macOS's words")
    func theBackgroundSectionFollowsTheRunningMacOS() {
        #expect(SystemSettingsVocabulary.backgroundSection(onMacOS: 15) == "Allow in the Background")
        #expect(SystemSettingsVocabulary.backgroundSection(onMacOS: 26) == "App Background Activity")
        #expect(SystemSettingsVocabulary.backgroundSection(onMacOS: 27) == "App Background Activity")

        // The sweeps read the sample versions; both vocabularies must be in them.
        let sampled = Set(
            SystemSettingsVocabulary.sampleMajorVersions
                .map(SystemSettingsVocabulary.backgroundSection(onMacOS:))
        )
        #expect(sampled == ["Allow in the Background", "App Background Activity"])
    }

    /// The where-to-look sits on the waiting row itself, because the first
    /// recorded fresh-install walkthrough never opened "Approval not
    /// appearing?" and spent its System Settings trip scrolling. A row that has
    /// its answer — or has not asked yet — carries no hint.
    @Test("A waiting row says where its approval lives; an answered row does not")
    func theWaitingRowCarriesItsLocation() throws {
        let background = PrivilegedComponentRow(component: .backgroundItem, approval: .waiting)
        #expect(
            try #require(background.locationHint(onMacOS: 15)).contains("Allow in the Background"))
        #expect(
            try #require(background.locationHint(onMacOS: 26)).contains("App Background Activity"))

        let blocking = PrivilegedComponentRow(component: .systemExtension, approval: .waiting)
        let hint = try #require(blocking.locationHint(onMacOS: 15))
        #expect(hint.contains("Network Extensions"))
        // The password prompt is announced before macOS springs it, so it
        // reads as expected rather than as an escalation.
        #expect(hint.contains("password"))
        // The ⓘ path kept its name through the macOS 26 rename.
        #expect(blocking.locationHint(onMacOS: 26) == hint)

        for approval in [PrivilegedComponentApproval.approved, .notRequested] {
            for component in PrivilegedComponent.allCases {
                let row = PrivilegedComponentRow(component: component, approval: approval)
                #expect(row.locationHint(onMacOS: 15) == nil)
                #expect(row.locationHint(onMacOS: 26) == nil)
            }
        }

        // VoiceOver hears the where along with the state.
        #expect(background.accessibilityLabel.contains(background.detail))
    }

    /// The recovery fixes name the section in the running macOS's words too —
    /// they are the sentences someone follows step by step.
    @Test("Recovery steps name the background section in the running macOS's words")
    func theRecoveryStepsFollowTheRunningMacOS() {
        let recoveries = [
            PrivilegedComponentRecovery(component: .backgroundItem, obstacle: .notAllowed),
            PrivilegedComponentRecovery(
                component: .backgroundItem, obstacle: .registrationNotFound),
        ]
        for recovery in recoveries {
            #expect(recovery.steps(onMacOS: 15).contains { $0.contains("Allow in the Background") })
            #expect(recovery.steps(onMacOS: 26).contains { $0.contains("App Background Activity") })
        }
    }

    /// The acknowledgment "Try again" leaves behind is a report, and the two
    /// things it can report are different sentences — a single "checked" that
    /// said nothing about the answer would be as uninformative as the silence it
    /// replaces (issue #55).
    @Test("Both answers Try again can bring back are said, and said differently")
    func everyRecheckSaysWhatItFound() {
        let messages = ApprovalsRecheck.allCases.map(\.message)

        #expect(Set(messages).count == messages.count)
        #expect(messages.allSatisfy { !$0.isEmpty })
        #expect(ApprovalsRecheck.answerUnchanged.message.contains("same"))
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

    @Test("One title for the whole flow, and only three steps exist")
    func oneTitleThreeSteps() {
        #expect(OnboardingCopy.windowTitle == "Set Up Retreat")
        #expect(OnboardingStep.count == 3)
        #expect(OnboardingStep.allCases.map(\.number) == [1, 2, 3])
    }

    /// The welcome keeps the honesty boundary as one clause (ADR 0001) — the
    /// full statement lives in Settings ▸ About. A welcome that dropped the
    /// clause would be the product claiming more than ADR 0001 allows.
    @Test("The welcome states the resistance boundary in plain language")
    func theWelcomeStatesTheBoundary() {
        let boundary = OnboardingCopy.boundaryFact

        #expect(boundary.contains("erasing macOS"))
        #expect(boundary.contains("Recovery"))
        #expect(OnboardingCopy.oneWayFact.contains("stopped early"))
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

        for state in FilterConsentState.allSampleStates {
            lines.append(contentsOf: FilterConsentRow(state: state).everyLine)
        }

        lines.append(contentsOf: ApprovalsRecheck.allCases.flatMap(\.everyLine))

        return lines
    }
}
