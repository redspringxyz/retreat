import SwiftUI

/// The last value staged in an optional the model can clear at any moment, kept
/// so a sheet or alert that is still on screen has something to render.
///
/// **Why this exists.** SwiftUI's force-unwrapping projection —
/// `Binding($model.pendingAddition)` — traps the instant the model clears the
/// optional while the presentation reading it is still updating. Not a
/// hypothetical: adding a Website killed Retreat on the first live-daemon
/// walkthrough, `EXC_BREAKPOINT` in `BindingOperations.ForceUnwrapping.get` on
/// the main thread (issue #72). Confirming an addition sets `pendingAddition` to
/// nil, and a `DaemonStatus` push landing in the same turn invalidates the scene
/// before the sheet has finished dismissing — so the sheet's body runs once
/// more, over nil, and force-unwraps it.
///
/// **The teardown window** is that gap between "the model cleared the optional"
/// and "the presentation is gone". Content rendered inside it is a leftover: it
/// is worth showing, because it is what the user was looking at a frame ago and
/// a blank sheet flashing during dismissal is worse, but it must never be
/// trusted to write. So the getter falls back to the last staged value and the
/// setter goes inert. The decision has already been made by the model; a write
/// arriving after it would put back exactly what the model cleared.
///
/// `@MainActor` is stated rather than inherited from the target's default
/// isolation, because the toolchain that honours that setting is newer than the
/// one CI builds with.
@MainActor
final class StagedPresentation<Value> {
    /// The most recent non-nil value seen through ``staged(_:)``.
    private var lastStaged: Value?

    /// `nonisolated` so a `View` can create one as a stored-property default
    /// without the surrounding type having to be main-actor-isolated first.
    nonisolated init() {}

    /// Explicit and left unoptimized because Swift 6.2.4's release-mode
    /// optimizer crashes on this class's deinit — a stack overflow recursing in
    /// `isCallerAndCalleeLayoutConstraintsCompatible` during the
    /// EarlyPerfInliner pass — whatever shape the class takes. Excluding the
    /// deinit from optimization sidesteps the pass; nothing here needs
    /// optimizing.
    @_optimize(none)
    deinit {}

    /// Records `current` when it is staged and reports what a presentation
    /// should render: the staged value, or the last one through the teardown
    /// window.
    ///
    /// Nil only before anything has ever been staged — which, for every caller
    /// here, is before the presentation reading it can be on screen at all.
    @discardableResult
    func staged(_ current: Value?) -> Value? {
        if let current { lastStaged = current }
        return current ?? lastStaged
    }

    /// A two-way binding into `source` that tolerates `source` being cleared
    /// while the presentation reading it is still updating.
    ///
    /// The getter never force-unwraps, and the setter is inert once the model
    /// has cleared the value, for the reason given above.
    func binding(into source: Binding<Value?>) -> Binding<Value>? {
        guard let fallback = staged(source.wrappedValue) else { return nil }
        return Binding(
            get: { self.staged(source.wrappedValue) ?? fallback },
            set: { newValue in
                guard source.wrappedValue != nil else { return }
                self.lastStaged = newValue
                source.wrappedValue = newValue
            }
        )
    }
}
