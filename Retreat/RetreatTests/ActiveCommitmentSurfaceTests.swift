import Foundation
import RetreatCore
import RetreatIPC
import Testing

@testable import Retreat

/// The acceptance criterion this ticket exists to keep: **no control that stops,
/// pauses, shortens or shrinks a Commitment exists anywhere on the active
/// surfaces** — not enabled, not disabled, not hidden but reachable (ADR 0004,
/// ui-spec §9).
///
/// Reading the views is part of how that is established, but not all of it. The
/// views build their controls from ``StrengthenVerb/allCases`` and nothing else,
/// so enumerating that list here is enumerating the surface. A fourth verb
/// cannot appear on screen without appearing in this test first.
@MainActor
struct ActiveCommitmentSurfaceTests {
    /// The complete surface. Three verbs, all additive.
    @Test func theActiveSurfaceOffersExactlyThreeVerbsAndAllOfThemStrengthen() {
        #expect(StrengthenVerb.allCases == [.addWebsites, .addGroups, .extend])

        for verb in StrengthenVerb.allCases {
            #expect(verb.operation == .strengthen || verb.operation == .extend)
        }
    }

    /// The same list the daemon's wire surface is held to (ticket 0003). If a
    /// weakening verb were ever added to the UI it would have to be named, and
    /// the name is what fails here.
    @Test func noVerbNamesAWeakeningAction() {
        for verb in StrengthenVerb.allCases {
            let named = Set(Self.words(in: verb.rawValue))
                .intersection(DaemonOperation.forbiddenVerbs)
            #expect(named.isEmpty, "the active surface offers “\(verb.rawValue)”, naming \(named)")
        }
    }

    /// Guards the guard: if the verb list or the splitter regressed, the check
    /// above could pass vacuously.
    @Test func aHypotheticalWeakeningVerbWouldBeCaught() {
        for candidate in ["stopCommitment", "shortenEndTime", "removeWebsites", "pause"] {
            let named = Set(Self.words(in: candidate))
                .intersection(DaemonOperation.forbiddenVerbs)
            #expect(!named.isEmpty, "\(candidate) should have been caught")
        }
    }

    /// Splits a camel-cased identifier into lowercase words, the same way the
    /// daemon's wire-surface test does, so "extend" is never mistaken for "end".
    private static func words(in identifier: String) -> [String] {
        var words: [String] = []
        var current = ""
        for character in identifier {
            if character.isUppercase, !current.isEmpty {
                words.append(current.lowercased())
                current = ""
            }
            if character.isLetter {
                current.append(character)
            } else if !current.isEmpty {
                words.append(current.lowercased())
                current = ""
            }
        }
        if !current.isEmpty { words.append(current.lowercased()) }
        return words
    }

    /// Nothing on the surface can name a weakening action in its user-visible
    /// copy either — a "Pause Commitment" button would be just as real if it
    /// were spelled out in a title rather than a case name.
    @Test func noVerbTitleOffersToStopPauseOrShortenAnything() {
        let offers = StrengthenVerb.allCases.map(\.title)
            + StrengthenVerb.allCases.map(\.subtitle)

        let forbidden = [
            "stop", "pause", "cancel", "shorten", "remove", "unblock", "exception",
            "emergency", "end early", "undo",
        ]
        for offer in offers {
            for word in forbidden {
                #expect(
                    offer.range(of: word, options: .caseInsensitive) == nil,
                    "“\(offer)” offers to \(word)"
                )
            }
        }
    }

    // MARK: - Extension can only ever add

    /// There is no negative extension, and no zero one: the type cannot express
    /// a shorter End Time (story 32).
    @Test func everyExtensionOptionAddsTime() {
        #expect(!ExtensionOption.offered.isEmpty)
        for option in ExtensionOption.offered {
            #expect(option.additionalSeconds > 0)
        }
    }

    @Test func anExtensionOfZeroOrLessCannotBeConstructed() {
        #expect(ExtensionOption(minutes: 0) == nil)
        #expect(ExtensionOption(minutes: -30) == nil)
    }

    /// The presets are narrowed by whatever room is left inside the original
    /// 24-hour boundary.
    @Test func optionsAreClampedToTheRoomLeftInsideTheBoundary() {
        let available = ExtensionOption.available(within: 45 * 60)

        #expect(available.map(\.minutes) == [15, 30])
    }

    /// With less room than the smallest preset, the remainder itself is offered
    /// — in whole minutes, so a proposal cannot round its way past the boundary.
    @Test func theLastFewMinutesBeforeTheBoundaryStayReachable() throws {
        let available = ExtensionOption.available(within: 7 * 60 + 45)

        let only = try #require(available.first)
        #expect(available.count == 1)
        #expect(only.minutes == 7)
        #expect(only.additionalSeconds <= 7 * 60 + 45)
    }

    @Test func atTheBoundaryNothingIsOffered() {
        #expect(ExtensionOption.available(within: 0).isEmpty)
        #expect(ExtensionOption.available(within: 30).isEmpty)
    }

    // MARK: - Scope additions are additive by construction

    @Test func aScopeAdditionPreviewSeparatesWhatWouldActuallyChange() {
        let scope = Scope(domains: [Domain("reddit.com")!])
        let preview = ScopeAdditionPreview(
            resolved: [
                Domain("reddit.com")!,
                // Hierarchical coverage: already blocked by reddit.com.
                Domain("old.reddit.com")!,
                Domain("youtube.com")!,
            ],
            against: scope
        )

        #expect(preview.newToScope.map(\.name) == ["youtube.com"])
        #expect(preview.alreadyInScope.map(\.name) == ["old.reddit.com", "reddit.com"])
        #expect(preview.addsNothing == false)
        #expect(preview.resolvedCount == 3)
    }

    @Test func anAdditionThatChangesNothingSaysSo() {
        let preview = ScopeAdditionPreview(
            resolved: [Domain("old.reddit.com")!],
            against: Scope(domains: [Domain("reddit.com")!])
        )

        #expect(preview.addsNothing)
    }
}
