import Foundation
import RetreatCore
import RetreatIPC
import RetreatStorage
import Testing

@testable import Retreat

/// The glossary is not advisory: `CONTEXT.md` and ui-spec §3 name the terms
/// product copy must use and the synonyms it must never use. This sweeps every
/// string the collection UI derives and fails on a rejected term.
///
/// Literal strings inside the view bodies are outside this net and are checked
/// by reading them; everything with a copy builder behind it is checked here.
@MainActor
struct CanonicalLanguageTests {
    /// Rejected synonyms from `CONTEXT.md` / ui-spec §3, as whole-word
    /// patterns. "Block" as a *verb* is fine and stays out of this list — the
    /// rejected noun is "block list"; a Commitment is never "a block".
    private let rejected = [
        #"\bdomain rules?\b"#,
        #"\bsite rules?\b"#,
        #"\bblock ?lists?\b"#,
        #"\btags?\b"#,
        #"\bcategor(y|ies)\b"#,
        #"\bfocus sessions?\b"#,
        #"\btimers?\b"#,
        #"\bdeadlines?\b"#,
        #"\bsnapshots?\b"#,
        #"\bempty selection\b"#,
        #"\bexpiry time\b"#,
        #"\bfailed\b"#,
        #"\bdisabled\b"#,
        #"\bbroken\b"#,
        #"\binactive\b"#,
        #"\beverything\b"#,
        #"\block(ed)?\b"#,
    ]

    @Test func noUserFacingCopyUsesARejectedSynonym() {
        for line in copyCorpus() {
            for pattern in rejected {
                let options: String.CompareOptions = [.regularExpression, .caseInsensitive]
                #expect(
                    line.range(of: pattern, options: options) == nil,
                    "“\(line)” uses a rejected term matching \(pattern)"
                )
            }
        }
    }

    /// The canonical terms should actually appear — a corpus that avoided the
    /// synonyms by avoiding the concepts would pass the test above.
    @Test func theCanonicalTermsAreTheOnesInUse() {
        let corpus = copyCorpus().joined(separator: "\n")

        for term in ["Website", "Group", "Commitment", "Scope", "End Time", "All Websites"] {
            #expect(corpus.contains(term), "no copy mentions \(term)")
        }
    }

    // MARK: - Corpus

    private func copyCorpus() -> [String] {
        var lines: [String] = []
        lines.append(contentsOf: ribbonCopy())
        lines.append(contentsOf: groupDeletionCopy())
        lines.append(contentsOf: websiteDeletionCopy())
        lines.append(contentsOf: additionCopy())
        lines.append(contentsOf: matchingCopy())
        lines.append(contentsOf: viewModelCopy())
        lines.append(contentsOf: activationCopy())
        lines.append(contentsOf: refusalCopy())
        lines.append(contentsOf: activeCommitmentCopy())
        lines.append(contentsOf: hardStatesCopy())
        lines.append(contentsOf: quitCopy())
        lines.append(contentsOf: menuBarCopy())
        lines.append(contentsOf: OnboardingCorpus.everyLine)
        lines.append(contentsOf: SettingsCopy.everyLine)
        lines.append(contentsOf: UpdateCopy.everyLine)
        lines.append(contentsOf: UninstallCopy.everyLine)
        lines.append(ProjectedEndTimeFormatter.poweredOffCaveat)
        return lines
    }

    /// The menu bar's entries and everything it says in each of the five states
    /// (ticket 0013). Every state, so a rejected synonym cannot hide in the one
    /// nobody previewed.
    private func menuBarCopy() -> [String] {
        let statuses: [EnforcementStatus] =
            [
                .setupIncomplete,
                .idle,
                .expired(endedAt: .now),
                .active(SampleCollection.commitment()),
                .active(SampleCollection.commitment(health: .degraded)),
            ] + DegradedReason.allCases.map(EnforcementStatus.enforcementUnverified)

        return MenuBarIntent.allCases.map { MenuBarItem(intent: $0).title }
            + statuses.flatMap { status -> [String] in
                let menu = MenuBarPresentation.describing(status)
                return [menu.headline, menu.detail, menu.accessibilityLabel]
                    + [menu.remainingSpoken, menu.statusBarText].compactMap { $0 }
            }
    }

    /// The quit-during-a-Commitment confirmation (ticket 0014, ADR 0013).
    private func quitCopy() -> [String] {
        [QuitCopy.title, QuitCopy.body, QuitCopy.keepOpen, QuitCopy.quit]
    }

    /// The Degraded treatment, the setup gate and both notifications
    /// (ticket 0011). Every variant, so a rejected synonym cannot hide in the
    /// one reason nobody previewed.
    private func hardStatesCopy() -> [String] {
        var lines = SampleCollection.everyDegradedPresentation.flatMap(\.everyLine)
        lines.append(DegradedCopy.strengthenStillAvailable)
        lines.append(DegradedCopy.scopeHeadingWhileNotBlocking)

        lines.append(contentsOf: [
            SetupGateCopy.title, SetupGateCopy.body, SetupGateCopy.action,
            SetupGateCopy.collectionStillEditable,
        ])

        lines.append(contentsOf: SampleCollection.everyNotification.map(\.title))
        lines.append(contentsOf: SampleCollection.everyNotification.map(\.body))

        return lines
    }

    private func activeCommitmentCopy() -> [String] {
        var lines = [
            ActiveCommitmentCopy.healthyBadge, ActiveCommitmentCopy.healthyDetail,
            ActiveCommitmentCopy.remainingHeading, ActiveCommitmentCopy.endTimeHeading,
            ActiveCommitmentCopy.scopeHeading, ActiveCommitmentCopy.startedHeading,
            ActiveCommitmentCopy.boundaryHeading, ActiveCommitmentCopy.boundaryReachedShort,
            ActiveCommitmentCopy.strengthenHeading, ActiveCommitmentCopy.strengthenSubtitle,
            ActiveCommitmentCopy.projectionMovedLaterTitle,
            ActiveCommitmentCopy.projectionMovedLaterBody, ActiveCommitmentCopy.dismissTitle,
            ActiveCommitmentCopy.scopeShowAll, ActiveCommitmentCopy.scopeShowLess,
            ActiveCommitmentCopy.strengthenWindowTitle,
            ActiveCommitmentCopy.strengthenChooserTitle,
            ActiveCommitmentCopy.strengthenChooserSubtitle,
            ActiveCommitmentCopy.irreversibleUntilEndTime,
            ActiveCommitmentCopy.addWebsitesTitle, ActiveCommitmentCopy.addWebsitesSubtitle,
            ActiveCommitmentCopy.addWebsitesCollectionHeading,
            ActiveCommitmentCopy.addWebsitesStagedHeading,
            ActiveCommitmentCopy.addWebsitesConfirm,
            ActiveCommitmentCopy.addWebsitesEmptyCollection,
            ActiveCommitmentCopy.typedWebsitePrompt, ActiveCommitmentCopy.typedWebsiteAdd,
            ActiveCommitmentCopy.typedWebsiteAlsoSaved, ActiveCommitmentCopy.nothingNewChosen,
            ActiveCommitmentCopy.alreadyInScope(Domain("reddit.com")!),
            ActiveCommitmentCopy.addGroupsTitle, ActiveCommitmentCopy.addGroupsSubtitle,
            ActiveCommitmentCopy.addGroupsNewHeading,
            ActiveCommitmentCopy.addGroupsAlreadyHeading,
            ActiveCommitmentCopy.addGroupsConfirm, ActiveCommitmentCopy.addGroupsNothingNew,
            ActiveCommitmentCopy.extendTitle, ActiveCommitmentCopy.extendSubtitle,
            ActiveCommitmentCopy.extendNewEndTimeHeading, ActiveCommitmentCopy.extendConfirm,
            ActiveCommitmentCopy.extendAmountHeading, ActiveCommitmentCopy.extendChooseAmount,
            ActiveCommitmentCopy.boundaryReached(latestPermittedEndTime: "~Fri 3:00 PM"),
            ActiveCommitmentCopy.expiredTitle, ActiveCommitmentCopy.expiredBody,
            ActiveCommitmentCopy.expiredDone,
            RemainingDurationText.spoken(for: 90 * 60),
            RemainingDurationText.spoken(for: 45),
        ]

        lines.append(contentsOf: StrengthenVerb.allCases.map(\.title))
        lines.append(contentsOf: StrengthenVerb.allCases.map(\.subtitle))
        lines.append(contentsOf: ExtensionOption.offered.map(\.title))

        let refusals: [DaemonError] = [
            .strengtheningAddsNoWebsites,
            .extensionDoesNotStrengthen(currentEndTime: ProjectedEndTime(date: .now)),
            .extensionExceedsActivationBoundary(latestPermittedEndTime: .now),
            .noActiveCommitment,
            .daemonUnavailable(detail: "not installed"),
            .daemonDidNotAnswer(afterSeconds: 5),
            .internalFailure(detail: "unexpected"),
        ]
        lines.append(contentsOf: refusals.map(ActiveCommitmentCopy.problem))
        return lines
    }

    private func activationCopy() -> [String] {
        var lines = [
            ActivationCopy.whatTitle, ActivationCopy.whatSubtitle, ActivationCopy.allWebsites,
            ActivationCopy.orSelectGroups, ActivationCopy.durationTitle,
            ActivationCopy.durationSubtitle, ActivationCopy.customDuration,
            ActivationCopy.previewTitle, ActivationCopy.durationHeading,
            ActivationCopy.endTimeHeading, ActivationCopy.scopeHeading,
            ActivationCopy.oneWayHeading, ActivationCopy.oneWayPermitted,
            ActivationCopy.oneWayForbidden, ActivationCopy.readinessChecking,
            ActivationCopy.readinessReady, ActivationCopy.readinessExpired,
            ActivationCopy.confirmConsequence, ActivationCopy.reviewAndConfirm,
            ActivationCopy.confirmWindowTitle, ActivationCopy.lastStep,
            ActivationCopy.holdTitle, ActivationCopy.holdInstruction,
            ActivationCopy.holdAccessibilityHint, ActivationCopy.backToPreview,
            ActivationCopy.startingCommitment, ActivationCopy.windowTitle,
            ActivationCopy.continueTitle, ActivationCopy.backTitle, ActivationCopy.cancelTitle,
            ActivationCopy.stepIndicator(3),
        ]

        let proposal = ActivationProposal(
            selection: .allWebsites,
            duration: CommitmentDuration.hours(2)!,
            collectionSnapshot: SampleCollection.populatedStore().websites
        )!
        let summary = ActivationSummary.describing(proposal, asOf: .now)
        lines.append(contentsOf: [summary.headline, summary.consequence])

        lines.append(contentsOf: DurationPreset.allCases.map(\.title))
        lines.append(
            contentsOf: [
                DurationChoice(mode: .custom, customHours: 0, customMinutes: 0).problem,
                DurationChoice(mode: .custom, customHours: 24, customMinutes: 59).problem,
            ].compactMap { $0 }
        )

        let model = ActivationFlowModel(
            websites: [],
            groups: [],
            authority: StubCommitmentAuthorityClient(),
            readinessChecker: StubEnforcementReadinessChecker()
        )
        model.selectionDraft.chooseAllWebsites()
        lines.append(contentsOf: [model.whatBeatProblem].compactMap { $0 })

        let grouped = ActivationFlowModel(
            websites: [],
            groups: [Group(name: "Social")],
            authority: StubCommitmentAuthorityClient(),
            readinessChecker: StubEnforcementReadinessChecker()
        )
        grouped.selectionDraft.toggleGroup(grouped.groups[0].id)
        lines.append(contentsOf: [grouped.whatBeatProblem].compactMap { $0 })

        return lines
    }

    private func refusalCopy() -> [String] {
        ActivationRefusalCause.allSampleCauses.flatMap { cause -> [String] in
            let refusal = ActivationRefusal(cause: cause)
            return [refusal.title, refusal.body, refusal.causeHeading, refusal.causeDetail,
                refusal.retryTitle]
        }
    }

    private func ribbonCopy() -> [String] {
        let statuses: [EnforcementStatus] =
            [
                .setupIncomplete,
                .idle,
                .expired(endedAt: .now),
                .active(SampleCollection.commitment()),
                .active(SampleCollection.commitment(health: .degraded)),
            ] + DegradedReason.allCases.map(EnforcementStatus.enforcementUnverified)
        return statuses.flatMap { status -> [String] in
            let ribbon = EnforcementRibbon.describing(status)
            return [ribbon.label, ribbon.detail]
                + [
                    EnforcementRibbon.collectionEditHint(for: status),
                    EnforcementRibbon.startUnavailableReason(for: status),
                ].compactMap { $0 }
        }
    }

    private func groupDeletionCopy() -> [String] {
        let store = SampleCollection.populatedStore()
        return store.groups.flatMap { group -> [String] in
            guard let impact = try? store.deletionImpact(ofGroup: group.id) else { return [] }
            let copy = GroupDeletionCopy(impact: impact, allGroups: store.groups)
            return [
                copy.title,
                copy.body(alsoDeletingExclusiveWebsites: false),
                copy.body(alsoDeletingExclusiveWebsites: true),
                copy.confirmButtonTitle,
            ] + [copy.optInLabel, copy.optInDetail, copy.optInFootnote].compactMap { $0 }
        }
    }

    private func websiteDeletionCopy() -> [String] {
        [nil, "~4:30 PM"].flatMap { endTime -> [String] in
            let copy = WebsiteDeletionCopy(
                domain: Domain("reddit.com")!,
                activeScopeEndTime: endTime
            )
            return [copy.title, copy.body, copy.confirmButtonTitle]
                + [copy.warning].compactMap { $0 }
        }
    }

    private func additionCopy() -> [String] {
        let normalizer = DomainNormalizer()
        let inputs = ["https://www.reddit.com/r/all", "reddit.com", "old.reddit.com", "bücher.de"]
        var lines = inputs.flatMap { input -> [String] in
            guard let normalization = try? normalizer.normalize(input) else { return [] }
            var addition = PendingWebsiteAddition(
                input: input,
                normalization: normalization,
                existingDomains: []
            )
            var result = [
                addition.inputHeading,
                addition.matchingSentence,
                addition.candidateDetail(for: .registrableDomain),
                addition.candidateDetail(for: .narrowerSubdomain),
            ]
            result.append(contentsOf: addition.summary.sentences)
            addition.choice = .narrowerSubdomain
            result.append(addition.matchingSentence)
            result.append(contentsOf: addition.summary.sentences)
            return result
        }

        let errors: [DomainNormalizationError] = [
            .emptyInput, .noHost, .invalidHostname("??"), .ipAddressUnsupported("127.0.0.1"),
            .publicSuffixOnly("co.uk"),
        ]
        lines.append(contentsOf: errors.map(AddWebsiteErrorCopy.message))
        return lines
    }

    private func matchingCopy() -> [String] {
        [WebsiteMatching.domainAndSubdomains, .subdomainOnly].flatMap {
            [$0.rowDescription, $0.entrySentence(for: Domain("old.reddit.com")!)]
        }
    }

    private func viewModelCopy() -> [String] {
        let populated = CollectionViewModel(
            store: SampleCollection.populatedStore(),
            enforcement: StubEnforcementStatusSource(status: .idle)
        )
        let active = CollectionViewModel(
            store: SampleCollection.populatedStore(),
            enforcement: StubEnforcementStatusSource(
                status: .active(SampleCollection.commitment())
            )
        )
        let empty = CollectionViewModel(
            store: SampleCollection.emptyStore(),
            enforcement: StubEnforcementStatusSource(status: .setupIncomplete)
        )

        populated.draftWebsite = "reddit.com"
        populated.submitDraftWebsite()

        return [
            populated.collectionSummary,
            populated.selectedSidebarTitle,
            populated.startCommitmentTitle,
            active.startCommitmentTitle,
            empty.collectionSummary,
        ]
            + [
                populated.duplicateNotice,
                empty.startCommitmentUnavailableReason,
                populated.startCommitmentUnavailableReason,
            ].compactMap { $0 }
    }
}
