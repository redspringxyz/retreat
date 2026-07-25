import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// What the menu bar says in each of the five product states (ui-spec §12, App
/// Map menu-bar matrix row), and the rule the whole surface exists to keep:
/// **no menu path can start a second Commitment**.
@MainActor
struct MenuBarPresentationTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func presentation(for status: EnforcementStatus) -> MenuBarPresentation {
        MenuBarPresentation.describing(status, asOf: now)
    }

    // MARK: - The matrix row

    @Test func beforeSetupPassesTheOnlyWayForwardIsFinishingSetup() {
        let menu = presentation(for: .setupIncomplete)

        #expect(menu.glyph == .setup)
        #expect(menu.items.map(\.intent) == [.finishSetup, .openSettings])
        #expect(menu.headline == SetupGateCopy.title)
    }

    @Test func idleOffersTheWindowAndTheFullActivationFlow() {
        let menu = presentation(for: .idle)

        #expect(menu.glyph == .idle)
        #expect(menu.items.map(\.intent) == [.openRetreat, .startCommitment, .openSettings])
    }

    @Test func anActiveCommitmentOffersStatusAndStrengtheningInsteadOfAStart() {
        let menu = presentation(for: .active(SampleCollection.commitment(observedAt: now)))

        #expect(menu.glyph == .active)
        #expect(
            menu.items.map(\.intent) == [.openRetreat, .viewStatusAndStrengthen, .openSettings]
        )
    }

    /// Degraded changes the treatment, never the verbs (App Map matrix,
    /// ADR 0018).
    @Test func degradedShowsTheSameEntriesUnderTheHatchedTreatment() throws {
        let menu = presentation(
            for: .active(SampleCollection.commitment(health: .degraded, observedAt: now))
        )
        let healthy = presentation(for: .active(SampleCollection.commitment(observedAt: now)))

        #expect(menu.glyph == .degraded)
        #expect(menu.items.map(\.intent) == healthy.items.map(\.intent))

        let degraded = try #require(menu.degraded)
        #expect(degraded.label == DegradedCopy.label)
    }

    /// The fail-open case: nothing is running and Retreat cannot verify that it
    /// is enforcing anything, so it will not offer to take on a Commitment
    /// (ADR 0018, stories 69–70).
    @Test func unverifiedEnforcementWithNoCommitmentOffersNoStart() throws {
        let menu = presentation(for: .enforcementUnverified(.failedOpen))

        #expect(menu.glyph == .degraded)
        #expect(menu.items.map(\.intent) == [.openRetreat, .openSettings])
        #expect(try #require(menu.degraded).claimsEnforcementIsInEffect == false)
    }

    /// The quiet beat, then Idle (App Map decision #7). The glyph is already
    /// back to Idle — nothing is running — and the menu carries the reflection.
    @Test func expiryIsAQuietLineAndTheIdleGlyph() {
        let menu = presentation(for: .expired(endedAt: now))

        #expect(menu.glyph == .idle)
        #expect(menu.detail == ActiveCommitmentCopy.expiredBody)
        #expect(menu.items.map(\.intent) == [.openRetreat, .openSettings])
    }

    // MARK: - The one rule

    /// The acceptance criterion, over every state a Commitment can be running
    /// in: a start entry never appears beside a live Commitment (ADR 0006).
    @Test func noMenuStateOffersASecondCommitmentWhileOneIsActive() {
        let running: [EnforcementStatus] = [
            .active(SampleCollection.commitment(observedAt: now)),
            .active(SampleCollection.commitment(health: .degraded, observedAt: now)),
        ]

        for status in running {
            let menu = presentation(for: status)
            #expect(!menu.items.contains { $0.intent == .startCommitment })
            #expect(menu.items.contains { $0.intent == .viewStatusAndStrengthen })
        }
    }

    /// And the converse, so the test above cannot pass by the menu having no
    /// entries at all.
    @Test func theStartEntryExistsExactlyWhereACommitmentCanBeStarted() {
        let states: [EnforcementStatus] = [
            .setupIncomplete, .idle, .enforcementUnverified(.pathUnverified),
            .expired(endedAt: now), .active(SampleCollection.commitment(observedAt: now)),
        ]

        for status in states {
            let offersStart = presentation(for: status).items
                .contains { $0.intent == .startCommitment }
            #expect(offersStart == status.canStartCommitment)
        }
    }

    /// The menu bar gets no verbs of its own — the closed list is the whole
    /// surface, and nothing in it stops, pauses or shortens anything
    /// (ADR 0004, ui-spec §9).
    @Test func noMenuEntryNamesAWeakeningAction() {
        let forbidden = [
            "stop", "pause", "cancel", "shorten", "remove", "unblock", "exception",
            "emergency", "end early", "undo", "disable", "turn off",
        ]

        for intent in MenuBarIntent.allCases {
            for word in forbidden {
                #expect(
                    MenuBarItem(intent: intent).title
                        .range(of: word, options: .caseInsensitive) == nil,
                    "the menu bar offers “\(MenuBarItem(intent: intent).title)”"
                )
            }
        }
    }

    // MARK: - Visibility

    /// The premise `main.swift` rests on: this bundle really is running inside
    /// a test host, so the entry point really does take the branch that leaves
    /// the `MenuBarExtra` scene out. Without this, the detection could silently
    /// stop working and the only symptom would be CI hanging again.
    @Test func theseTestsRunInATestHost() {
        #expect(MenuBarVisibility.isTestHost)
    }

    // MARK: - The glyph's companion text

    /// The wireframe's "solid + time" (Hard States D2). Only Active carries a
    /// number beside the glyph; every other state is the glyph alone.
    @Test func onlyAnActiveCommitmentPrintsTimeBesideTheGlyph() {
        let active = presentation(
            for: .active(SampleCollection.commitment(remaining: 103 * 60, observedAt: now))
        )

        #expect(active.statusBarText == "1:43")
        #expect(presentation(for: .idle).statusBarText == nil)
        #expect(presentation(for: .setupIncomplete).statusBarText == nil)
        #expect(presentation(for: .expired(endedAt: now)).statusBarText == nil)
    }

    /// Inside the menu the same duration is spoken, because a colon-separated
    /// clock reads badly in prose (ticket 0010's note on
    /// ``RemainingDurationText/spoken(for:)``).
    @Test func theMenuSaysTheRemainingDurationInWords() throws {
        let menu = presentation(
            for: .active(SampleCollection.commitment(remaining: 72 * 60, observedAt: now))
        )

        #expect(try #require(menu.remainingSpoken) == "1 hour 12 minutes remaining")
    }
}
