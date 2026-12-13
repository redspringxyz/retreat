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

    /// Terms the redesign retired from user-facing copy (ux-overhaul
    /// wireframes): "Commitment" is the only capitalized term the user learns.
    /// "Scope", "End Time", the macOS component nouns, and Degraded-as-headline
    /// all name things by what they do now — these are case-sensitive where the
    /// capital is the offence.
    private let retired = [
        #"\bScope\b"#,
        #"\bEnd Time\b"#,
        #"(?i)\bsystem extension\b"#,
        #"(?i)\bbackground item\b"#,
        // "Degraded" survives as the bare state tag, never leading a sentence.
        #"Degraded — "#,
        #"^Degraded ."#,
    ]

    @Test func noUserFacingCopyUsesARetiredTerm() {
        for line in copyCorpus() {
            for pattern in retired {
                #expect(
                    line.range(of: pattern, options: .regularExpression) == nil,
                    "“\(line)” uses the retired term \(pattern)"
                )
            }
        }
    }

    /// Websites and groups are ordinary lowercase words in prose. The
    /// title-case survivors are deliberate UI labels — the sidebar's
    /// "All Websites" and button titles like "Add Websites…" — and nothing
    /// else may capitalize them mid-sentence.
    @Test func websitesAndGroupsAreLowercaseInProse() {
        let allowedTitles = ["All Websites", "Add Websites", "Remove Website", "New Group"]

        for line in copyCorpus() {
            var prose = line
            for title in allowedTitles {
                prose = prose.replacingOccurrences(of: title, with: "")
            }
            // Sentence-leading capitals are ordinary English; the offence is a
            // capitalized noun mid-sentence.
            for pattern in [#"(?<!^)(?<!\. )\bWebsites?\b"#, #"(?<!^)(?<!\. )\bGroups?\b"#] {
                #expect(
                    prose.range(of: pattern, options: .regularExpression) == nil,
                    "“\(line)” capitalizes a plain word mid-sentence"
                )
            }
        }
    }

    /// The canonical terms should actually appear — a corpus that avoided the
    /// synonyms by avoiding the concepts would pass the test above.
    ///
    /// "Commitment" is the only capitalized term the user learns; websites,
    /// groups and blocking are plain words (ux-overhaul wireframes).
    @Test func theCanonicalTermsAreTheOnesInUse() {
        let corpus = copyCorpus().joined(separator: "\n")

        for term in ["website", "group", "Commitment", "blocked"] {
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
                return [menu.accessibilityLabel]
                    + [menu.headline, menu.detail, menu.statusBarText].compactMap { $0 }
            }
    }

    /// The quit-during-a-Commitment confirmation (ticket 0014, ADR 0013).
    private func quitCopy() -> [String] {
        [
            QuitCopy.title, QuitCopy.body(endTime: "around 4:30 PM"),
            QuitCopy.body(endTime: nil), QuitCopy.keepOpen, QuitCopy.quit,
        ]
    }

    /// The Degraded treatment, the setup gate and both notifications
    /// (ticket 0011). Every variant, so a rejected synonym cannot hide in the
    /// one reason nobody previewed.
    private func hardStatesCopy() -> [String] {
        var lines = SampleCollection.everyDegradedPresentation.flatMap(\.everyLine)

        lines.append(contentsOf: [
            SetupGateCopy.title, SetupGateCopy.body, SetupGateCopy.action,
        ])

        lines.append(contentsOf: SampleCollection.everyNotification.map(\.title))
        lines.append(contentsOf: SampleCollection.everyNotification.map(\.body))

        return lines
    }

    private func activeCommitmentCopy() -> [String] {
        var lines = [
            ActiveCommitmentCopy.healthyBadge,
            ActiveCommitmentCopy.remainingDetail(ends: "around 4:30 PM"),
            ActiveCommitmentCopy.projectionMovedLaterTitle,
            ActiveCommitmentCopy.projectionMovedLaterBody, ActiveCommitmentCopy.dismissTitle,
            ActiveCommitmentCopy.moreDomains(2), ActiveCommitmentCopy.showLess,
            ActiveCommitmentCopy.addWebsitesTitle,
            ActiveCommitmentCopy.addWebsitesCollectionHeading,
            ActiveCommitmentCopy.addWebsitesGroupsHeading,
            ActiveCommitmentCopy.addWebsitesStagedHeading,
            ActiveCommitmentCopy.addWebsitesConfirm,
            ActiveCommitmentCopy.addWebsitesEmptyCollection,
            ActiveCommitmentCopy.typedWebsitePrompt, ActiveCommitmentCopy.typedWebsiteAdd,
            ActiveCommitmentCopy.typedWebsiteClear,
            ActiveCommitmentCopy.typedWebsiteAlsoSaved, ActiveCommitmentCopy.nothingNewChosen,
            ActiveCommitmentCopy.alreadyBlocked(Domain("reddit.com")!),
            ActiveCommitmentCopy.oneWayReminder,
            ActiveCommitmentCopy.extendTitle,
            ActiveCommitmentCopy.extendLead(started: "9:14 AM", boundary: "Tue 9:14 AM"),
            ActiveCommitmentCopy.extendNewEndPrefix, ActiveCommitmentCopy.extendConfirm,
            ActiveCommitmentCopy.boundaryReached,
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
            ActivationCopy.windowTitle, ActivationCopy.blockHeading,
            ActivationCopy.allWebsites, ActivationCopy.forHeading,
            ActivationCopy.customDuration, ActivationCopy.reviewTitle,
            ActivationCopy.oneWayNote, ActivationCopy.readinessChecking,
            ActivationCopy.readinessReady, ActivationCopy.readinessExpired,
            ActivationCopy.beginTitle, ActivationCopy.startingCommitment,
            ActivationCopy.refusalDetailsHandle, ActivationCopy.tryAgainTitle,
            ActivationCopy.continueTitle, ActivationCopy.backTitle, ActivationCopy.cancelTitle,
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
                DurationChoice(mode: .custom, customText: "0:00").problem,
                DurationChoice(mode: .custom, customText: "25:00").problem,
                DurationChoice(mode: .custom, customText: "soon").problem,
            ].compactMap { $0 }
        )

        return lines
    }

    private func refusalCopy() -> [String] {
        ActivationRefusalCause.allSampleCauses.flatMap { cause -> [String] in
            let refusal = ActivationRefusal(cause: cause)
            return [refusal.headline, refusal.causeDetail, refusal.retryTitle]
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
            let copy = GroupDeletionCopy(impact: impact)
            return [
                copy.title,
                copy.body(alsoDeletingExclusiveWebsites: false),
                copy.body(alsoDeletingExclusiveWebsites: true),
                copy.confirmButtonTitle,
            ] + [copy.optInLabel].compactMap { $0 }
        }
    }

    private func websiteDeletionCopy() -> [String] {
        let copy = WebsiteDeletionCopy(
            domain: Domain("reddit.com")!,
            activeScopeEndTime: "around 4:30 PM"
        )
        return [copy.title, copy.body, copy.confirmButtonTitle]
    }

    private func additionCopy() -> [String] {
        let normalizer = DomainNormalizer()
        let inputs = ["https://old.reddit.com/r/all", "old.reddit.com"]
        var lines = inputs.flatMap { input -> [String] in
            guard let normalization = try? normalizer.normalize(input) else { return [] }
            let addition = PendingWebsiteAddition(
                input: input,
                normalization: normalization,
                existingDomains: []
            )
            return [
                addition.questionTitle,
                addition.candidateDetail(for: .registrableDomain),
                addition.candidateDetail(for: .narrowerSubdomain),
            ]
        }

        let errors: [DomainNormalizationError] = [
            .emptyInput, .noHost, .invalidHostname("??"), .ipAddressUnsupported("127.0.0.1"),
            .publicSuffixOnly("co.uk"),
        ]
        lines.append(contentsOf: errors.map(AddWebsiteErrorCopy.message))
        return lines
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
                populated.freshAdditionNote,
                empty.startCommitmentUnavailableReason,
                populated.startCommitmentUnavailableReason,
            ].compactMap { $0 }
    }
}
