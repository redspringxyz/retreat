import SwiftUI

/// Retreat's entry point, written out rather than left to `@main`.
///
/// **Why this file exists.** The unit tests are hosted by this app, and merely
/// *declaring* a `MenuBarExtra` scene sets up the status bar machinery — an
/// `isInserted` of `false` does not prevent it. On a machine without an
/// interactive window session that never completes: CI's runner sat through the
/// whole six-minute launch timeout and reported "test runner never began
/// executing tests after launching", where a developer Mac passes. Bisected on
/// CI: removing the scene took the job from a 7-minute timeout to 1m52s green.
///
/// SwiftUI offers no way to leave a scene out of a `some Scene` body —
/// `SceneBuilder` has no `buildOptional` — so the choice has to be made one
/// level up, at the entry point, where it is a plain `if`.
///
/// The test host is deliberately bare. Nothing in `RetreatTests` renders a
/// scene: every rule the menu bar and the window keep is tested against models
/// and pure functions, so the host's only job is to exist and load the bundle.
/// It is better for it to do nothing else — the shipping composition opens an
/// XPC connection to the privileged daemon and can post notifications, and a
/// test run should do neither.
if MenuBarVisibility.isTestHost {
    TestHostApp.main()
} else {
    RetreatApp.main()
}

/// The app a test bundle is loaded into: one empty window and no composition.
struct TestHostApp: App {
    var body: some Scene {
        Window("Retreat", id: "test-host") {
            EmptyView()
        }
    }
}
