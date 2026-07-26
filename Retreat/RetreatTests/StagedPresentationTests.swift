import SwiftUI
import Testing

@testable import Retreat

/// The teardown window of issue #72: what a sheet still on screen reads, and
/// what it is allowed to write, once the model has cleared the state behind it.
///
/// What these pin is the seam, not the race. Whether SwiftUI re-evaluates a
/// sheet's body after the optional driving it goes nil is a property of the
/// composed scene graph under live `DaemonStatus` churn, and no test in this
/// target assembles that; the manual case in `docs/design/ui-spec.md` § 17 is
/// the coverage for it. These pin the one thing that can be pinned: that the
/// binding handed to that body never force-unwraps, and never writes back into a
/// decision the model has already made.
@MainActor
struct StagedPresentationTests {
    /// Stands in for the view model's staged optional — somewhere a `Binding`
    /// can actually read and write.
    @MainActor
    private final class Model {
        var pending: String?

        var binding: Binding<String?> {
            Binding(get: { self.pending }, set: { self.pending = $0 })
        }
    }

    @Test func thereIsNothingToPresentBeforeAnythingHasBeenStaged() {
        let model = Model()
        let staged = StagedPresentation<String>()

        #expect(staged.staged(model.pending) == nil)
        #expect(staged.binding(into: model.binding) == nil)
    }

    @Test func theBindingReadsAndWritesThroughWhileTheValueIsStaged() throws {
        let model = Model()
        model.pending = "reddit.com"
        let staged = StagedPresentation<String>()
        let binding = try #require(staged.binding(into: model.binding))

        #expect(binding.wrappedValue == "reddit.com")

        binding.wrappedValue = "old.reddit.com"

        #expect(model.pending == "old.reddit.com")
        #expect(binding.wrappedValue == "old.reddit.com")
    }

    @Test func theGetterFallsBackToTheLastStagedValueAfterTheModelClearsIt() throws {
        let model = Model()
        model.pending = "reddit.com"
        let staged = StagedPresentation<String>()
        let binding = try #require(staged.binding(into: model.binding))

        model.pending = nil

        // The read that used to be `BindingOperations.ForceUnwrapping.get`.
        #expect(binding.wrappedValue == "reddit.com")
    }

    @Test func theGetterFallsBackToTheValueWrittenThroughIt() throws {
        let model = Model()
        model.pending = "reddit.com"
        let staged = StagedPresentation<String>()
        let binding = try #require(staged.binding(into: model.binding))

        binding.wrappedValue = "old.reddit.com"
        model.pending = nil

        #expect(binding.wrappedValue == "old.reddit.com")
    }

    @Test func theSetterIsInertOnceTheModelHasClearedTheValue() throws {
        let model = Model()
        model.pending = "reddit.com"
        let staged = StagedPresentation<String>()
        let binding = try #require(staged.binding(into: model.binding))

        model.pending = nil
        binding.wrappedValue = "youtube.com"

        // Neither the model's decision undone, nor the snapshot rewritten.
        #expect(model.pending == nil)
        #expect(binding.wrappedValue == "reddit.com")
    }

    @Test func stagingAgainReplacesTheSnapshot() throws {
        let model = Model()
        model.pending = "reddit.com"
        let staged = StagedPresentation<String>()
        _ = staged.binding(into: model.binding)

        model.pending = nil
        model.pending = "youtube.com"
        let binding = try #require(staged.binding(into: model.binding))
        model.pending = nil

        #expect(binding.wrappedValue == "youtube.com")
    }

    @Test func stagedReportsTheCurrentValueAndThenTheSnapshot() {
        let staged = StagedPresentation<Int>()

        #expect(staged.staged(nil) == nil)
        #expect(staged.staged(7) == 7)
        #expect(staged.staged(nil) == 7)
        #expect(staged.staged(9) == 9)
        #expect(staged.staged(nil) == 9)
    }
}
