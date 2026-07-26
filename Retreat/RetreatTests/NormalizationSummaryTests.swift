import RetreatCore
import Testing

@testable import Retreat

/// ADR 0002's visible normalization: whatever the normalizer did to the input
/// must be sayable in plain language before anything is saved.
@MainActor
struct NormalizationSummaryTests {
    private func summary(_ input: String, _ resolved: String) -> NormalizationSummary {
        NormalizationSummary.summarizing(input: input, resolvedTo: Domain(resolved)!)
    }

    /// The sentence the wireframe prints for the canonical paste.
    @Test func namesEveryPartRemovedFromAPastedURL() {
        let summary = summary("https://www.reddit.com/r/all", "reddit.com")

        #expect(summary.removedPartTexts == ["https://", "www.", "the path"])
        #expect(summary.sentences == ["Removed `https://`, `www.`, and the path."])
    }

    @Test func aBareRegistrableDomainHasNothingToReport() {
        #expect(summary("reddit.com", "reddit.com").isEmpty)
    }

    @Test func reportsAStrippedWWWOnItsOwn() {
        #expect(summary("www.reddit.com", "reddit.com").removedPartTexts == ["www."])
        #expect(summary("www.reddit.com", "reddit.com").sentences == ["Removed `www.`."])
    }

    @Test func reportsAPort() {
        #expect(summary("reddit.com:8080", "reddit.com").removedPartTexts == ["the port"])
    }

    @Test func reportsATrailingDot() {
        #expect(summary("reddit.com.", "reddit.com").removedPartTexts == ["the trailing dot"])
    }

    @Test func reportsUserInfo() {
        #expect(
            summary("https://me@reddit.com", "reddit.com").removedPartTexts
                == ["https://", "the user name"]
        )
    }

    @Test func reportsLowercasing() {
        #expect(summary("REDDIT.com", "reddit.com").notes == ["Lowercased the name."])
    }

    @Test func explainsPunycodeInTermsOfWhatRetreatSees() {
        let summary = summary("bücher.de", "xn--bcher-kva.de")

        #expect(summary.removedParts.isEmpty)
        #expect(summary.notes.count == 1)
        #expect(summary.notes[0].contains("xn--bcher-kva.de"))
        #expect(summary.notes[0].contains("on the network"))
    }

    /// A host whose registrable domain *is* `www.…` keeps its label, so nothing
    /// may claim a `www.` was removed.
    @Test func doesNotClaimToStripAWWWTheSavedDomainKeeps() {
        #expect(summary("www.ck", "www.ck").removedParts.isEmpty)
    }

    /// An embedded URL inside a path is not a scheme of the input.
    @Test func doesNotMistakeAnEmbeddedURLForAScheme() {
        #expect(
            summary("google.com/redirect?url=https://reddit.com", "google.com").removedPartTexts
                == ["the path"]
        )
    }

    /// A narrower subdomain keeps its own spelling; only the trappings go.
    @Test func summarizesAgainstAKeptNarrowSubdomain() {
        let summary = summary("https://old.reddit.com/r/all", "old.reddit.com")

        #expect(summary.removedPartTexts == ["https://", "the path"])
    }

    @Test func listsReadAsEnglish() {
        #expect(NormalizationSummary.list([]) == "")
        #expect(NormalizationSummary.list(["a"]) == "a")
        #expect(NormalizationSummary.list(["a", "b"]) == "a and b")
        #expect(NormalizationSummary.list(["a", "b", "c"]) == "a, b, and c")
    }
}
